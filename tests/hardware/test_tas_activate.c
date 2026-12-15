/**
 * @file test_tas_activate.c
 * @brief IOCTL_AVB_TAS_ACTIVATE on a real adapter: first gate schedule, wire behaviour, state, refusal, cleanup (#357)
 *
 * Without arguments every contained case runs, one after another in this process (#487): each with its own device handle,
 * adapter discovery, setup, cleanup, counts and result; a failed, blocked or unsupported case never ends the run, and the exit
 * status is 0 only when every case passed (tests/ioctl/tas_activate_cases.h, TC-MOCK-064). Arguments select cases; each is also
 * its own registered runner entry:
 *   --hold   TEST-TAS-API-004 (#369, Verifies #357 and #350), case TC-TASAPI-004, per #369's amendments of 2026-11-18 (P2 step 5)
 *            and 2026-11-19 (oracle: executable accepted-unverified HOLD) against #365 13.1-13.4 and its published R1/R2/R4/R5/R7
 *            (#352 R1, #351, #362): the versioned AVB_TAS_OP_REQUEST (144 bytes, version 1) on IOCTL_AVB_TAS_ACTIVATE_80C
 *            (0x0017A030). Each request carries a distinct non-zero client_op_id, the bound net_luid, pre_activation HOLD,
 *            debug_fault 0, AVB_TAS_F_ACCEPT_UNVERIFIED (#362: it authorizes execution of an unqualified HOLD control, never
 *            HARDWARE_VERIFIED) and the generation and epoch of the test's own query taken immediately before the race. When that
 *            query is not valid the proved pre-state's pair is sent as the last observed one and printed NOT measured; 0 = not
 *            reported, never a wildcard and never fabricated. The request carries no link speed: that query's driver-owned
 *            link_speed_mbps (#351 R2) and limits.tier_hold are measured facts, printed. Checks of this mode (the legacy lines
 *            below describe --pass and --fault):
 *              ACCESS      a read-only bound handle: STATUS_ACCESS_DENIED (raw NTSTATUS) with no output on 0x80C, GET_TAS_STATE
 *                          still served.
 *              METADATA    the query before the race reports a non-zero generation and epoch (#352 R1 L13): 0 is FAIL (an
 *                          implementation RED, never a valid control), a query that is not valid INCONCLUSIVE (not measured). Its own
 *                          line; the race still runs with what was measured.
 *              COMMIT      two bound open instances race the same schedule (tas_hold_commit, TC-MOCK-062): exactly one
 *                          STATUS_SUCCESS with Information 144, bytes 0-135 equal to what it sent, reserved1 0, no out_flags bit but
 *                          bit 0, and AVB_TAS_OUT_UNVERIFIED_CONFIG_ACTIVE exactly when acceptance acted (#365 R4): tier
 *                          IMPLEMENTED_UNVERIFIED bit 0, IMPLEMENTED_VERIFIED 0; the other STATUS_DEVICE_BUSY or
 *                          STATUS_INVALID_DEVICE_STATE with Information 0. With the tier not reported, or the query not valid, the
 *                          output is printed and COMMIT is INCONCLUSIVE, never PASS. FAIL: STATUS_INVALID_DEVICE_REQUEST (0x80C not
 *                          served, never SKIP); an incomplete success or a wrong output; two successes; a success of a request
 *                          carrying 0; a tier refusal STATUS_REQUEST_NOT_ACCEPTED of the accepted control (R4: the flag acts);
 *                          STATUS_IO_TIMEOUT or STATUS_IO_DEVICE_ERROR (R5 BASE_PASSED / COMMITTED_UNTIMED, named; the shared
 *                          STATUS_IO_DEVICE_ERROR is no outcome detail); both refused STATE with a 0 sent (the zero metadata named
 *                          as the likely cause, never an excuse); a STATE refusal with an established pair unchanged across the race
 *                          on an adapter measured clean immediately before it; NOT_READY at a speed measured unchanged and non-zero
 *                          around it; any other captured completion (checked before any INCONCLUSIVE) or output. INCONCLUSIVE: a
 *                          completion not captured; a STATE refusal with the pair changed or not measured around the race; NOT_READY
 *                          with the speed unknown, changed or not measured; a STATE refusal or a success when the adapter was not
 *                          measured clean immediately before the race (GET_TAS_STATE CLEAN and a clean query, as the proved
 *                          pre-state; NOT_CLEAN, R7 step 9, shares STATUS_INVALID_DEVICE_STATE); each measurement printed. Observed
 *                          violations are kept when another measurement is missing.
 *              STATE       GET_TAS_STATE ARMED with the requested gate list. REFUSE: a further accepted activation on the armed
 *                          adapter is STATUS_INVALID_DEVICE_STATE with Information 0 and no reported state change. Both need a
 *                          committed schedule (exactly one STATUS_SUCCESS with the 144-byte reply; its output is COMMIT's to judge);
 *                          without one they are BLOCKED. The further request carries the generation and epoch of the query after
 *                          the race (BLOCKED, not sent, when that query fails). NOT_CLEAN and STATE_CONFLICT share that status
 *                          (#365 13.3, 13.4), so a refusal is PASS only when that query reports a non-zero generation and epoch;
 *                          with 0 (not reported) it is INCONCLUSIVE. Acceptance, output or a changed schedule is FAIL.
 *              GENERATION  (tas_hold_generation, TC-MOCK-063; #352 R1 L2/L7/L9) the query after the race reports the generation of
 *                          the query before it plus one per commit or BASE_PASSED (STATUS_IO_TIMEOUT, #365 R5: writes attempted)
 *                          and none per refusal before any write, in the same context
 *                          (epoch unchanged). A 0 or a query not valid before or after, a changed epoch, or a completion whose write
 *                          attempt is not established (not captured; a status shared by outcomes before and after a write, R5/R8)
 *                          is INCONCLUSIVE, named; a decrease is FAIL.
 *              LOOKUP      evidence only: a query carrying the committed client_op_id, on the committing open instance (#365
 *                          13.1), prints lookup_result (the producer stage expects NOT_IMPLEMENTED; success-record retrieval is
 *                          #460, never asserted here).
 *              WIRE, STATUS, CLEANUP, RESTORE  as below; WIRE needs a committed schedule and an established observer.
 *            The competing request carries the same schedule, so after a commit its own hardware effect cannot be separated from
 *            the winner's: the query after the race is printed as evidence of one schedule, not as proof that the refusal wrote
 *            nothing. Expected RED against a driver without the 0x80C producer: COMMIT FAIL (not served), METADATA FAIL while the
 *            query reports 0, GENERATION INCONCLUSIVE (not reported), the dependent lines BLOCKED, ACCESS PASS (the I/O manager
 *            refuses the read-only handle whatever the handler). Passing COMMIT does not establish K2 (#352), and an accepted
 *            unverified commit is not HARDWARE_VERIFIED.
 *   --pass   TEST-TAS-API-005 (#370, Verifies #357), case TC-TASAPI-005, per its amendment of 2026-11-19: the 144-byte
 *            version-1 AVB_TAS_OP_REQUEST on IOCTL_AVB_TAS_ACTIVATE_80C (0x0017A030) with pre_activation PASS (2), debug_fault 0,
 *            flags 0, a distinct non-zero client_op_id, the bound net_luid and the generation and epoch of the test's own query
 *            (0 = not reported, printed as such, never fabricated), the HOLD schedule and the same BaseT lead. Function 71 is not
 *            called by this mode (its withdrawal is #368's LEGACY_FUNCTION_71).
 *              ACCESS   as for --hold: a read-only bound handle gets STATUS_ACCESS_DENIED on 0x80C, GET_TAS_STATE still served.
 *              COMMIT   under #365's R7 order a header-valid PASS completes STATUS_NOT_IMPLEMENTED, Information 0, before the
 *                       metadata, schedule, link and tier checks and before any register or PHC access, until ADR-TSN-003
 *                       (#363). Measured against the proved-clean pre-state: the TAS record stays CLEAN, the restoration set
 *                       (DES 12.5) stays as captured register by register (a register unread in either reply is a missing
 *                       measurement and never suppresses the comparison of the others, PR #484), and a reported generation
 *                       stays unchanged (0 is neither a value nor
 *                       evidence of no change). SKIP_NOT_IMPLEMENTED only for that completion with every applicable
 *                       observation established, never PASS. STATUS_INVALID_DEVICE_REQUEST (0x80C not served), any other
 *                       completion or output, or a measured change is FAIL, also STATE_CONFLICT with zero metadata (PASS
 *                       is recognized first under R7). Expected completion without an observed change but with a
 *                       measurement missing is INCONCLUSIVE, each missing measurement named; observed violations are kept
 *                       even when other measurements are missing. STATE, REFUSE and WIRE do not apply.
 *            No link is required by the request (it carries no link speed); the cleanup's TX probe still needs one.
 *   --fault  function-71 WITHDRAWAL check, case TC-TASACT-FAULT-001 (D-C, Q 2026-11-21, supplementary resolution on #482 and
 *            #357; formerly the legacy failed-rollback regression of PR #397, kept executable until the atomic cutover). The
 *            request it always sent (the verified HOLD set with the fault selector 13, 80 bytes) goes to the withdrawn function 71:
 *              WITHDRAWN  STATUS_INVALID_DEVICE_REQUEST with no output is PASS; a served request is FAIL; an uncaptured status
 *                         INCONCLUSIVE.
 *              UNCHANGED  the restoration set register by register against the pre-state query and the record CLEAN; a measured
 *                         change is FAIL, a missing measurement INCONCLUSIVE.
 *            It proves only that function 71 is refused: never fault/rollback evidence, which is --fault-versioned's. No link is
 *            required; the cleanup's TX probe still needs one. Expected RED before the cutover: function 71 is still served.
 *   --metadata-events  case TC-TASACT-META-001 (#357 producer; #352 R1 L9 and L10). Per TAS adapter, from the proved pre-state,
 *            each line one generation measurement across one event (meta_line: two valid replies with a non-zero pair in the
 *            same context, else INCONCLUSIVE; any other measured move FAIL):
 *              CLEAN_EVENT    PHC_OFFSET_ADJUST +1 us while the record is CLEAN: +0 (L10 applies to a retained schedule only).
 *              COMMIT         the versioned HOLD (explicit acceptance, the pair just queried) commits: the retained schedule
 *                             the L10 lines need; without it they are BLOCKED (prerequisite), never judged.
 *              RESEED_SET     SET_TIMESTAMP (current PHC + 1 s, a PHC reseed) with the schedule retained: +1 (L10).
 *              STATUS_SET     the schedule status after that reseed, the first event since the commit (#350; tas_status_reseed, TC-MOCK-072,
 *                             as STATUS_OFFSET below). Required: INCONSISTENT with PHC_RESET_SINCE_COMMIT (#365 12.4
 *                             S2), commit PHC_DISCONTINUOUS with the committed schedule and its bracket (12.2), next NONE when every
 *                             compared field equals the committed schedule (R1); otherwise exactly the mismatch reasons besides and
 *                             next UNKNOWN/SLOT_UNATTRIBUTED (R2, tas_status_match); a comparison that cannot be established is
 *                             INCONCLUSIVE. RETAINED or a progression status as before the event is FAIL; a reply whose
 *                             inputs are not observable must be UNKNOWN (S1) and is then INCONCLUSIVE. Judged only with the line's own
 *                             context: this case's commit (epoch, expected_generation + 1) in the query before, the event completed and
 *                             its effect on the PHC measured (here: the step against wall time, tas_phc_step), exactly one generation
 *                             step in the query after, and no reset reported before. Anything missing: INCONCLUSIVE, never PASS.
 *              ONCE           a second query after the same event: +0 (L10: once per event, never per query).
 *              RESEED_OFFSET  PHC_OFFSET_ADJUST +1 us with the schedule retained: +1 (L10, another reseed event).
 *              DISARM_NOWRITE DISARM_TAS completing STATUS_NOT_SUPPORTED (its device path writes nothing): +0 (L9).
 *              SETUP_WRITE    SETUP_TAS completing STATUS_SUCCESS (registers written): exactly +1 (L9).
 *              SETUP_NOWRITE  SETUP_TAS refused before its first TAS write: +0 (L9, #503). SYSTIM frozen (SET_HW_TIMESTAMPING
 *                             enable=0) and zeroed through the Debug-only WRITE_REGISTER at the SYSTIML/SYSTIMH offsets the HAL
 *                             reports in QUERY_HW_SNAPSHOT version 2 (no offset in this test); each unestablished setup step is
 *                             INCONCLUSIVE, and on a Release build the line is INCONCLUSIVE (never PASS).
 *            Then the owned NIC-cycle cleanup. Not reachable here and therefore not judged: a failed register read before the
 *            first write in the legacy setup_tas, and the bring-up init_ptp reseed (L10).
 *            Per TAS adapter a second case follows, TC-TASACT-META-002 (#357 F1; #352 R1 L8/L10), a complete run of its own with its own
 *            handles, proved pre-state and owned NIC-cycle cleanup: the same ordering question made deterministic by the Debug-only
 *            hold control (#505, no repetition). On the CLEAN record one PHC_OFFSET_ADJUST (+1 us) is held before its physical write
 *            and a HOLD ACTIVATE (explicit acceptance, the pair just queried) is sent while it is held. Judged from the driver's
 *            markers of this arm and this op id, never from the order in which the IOCTLs return:
 *              WINDOW      the ACTIVATE arrived between hold begin and hold end, both operations really completed (the write
 *                          STATUS_SUCCESS, the ACTIVATE COMMITTED) and commit and write do not overlap. Both orders are valid; the
 *                          observed one is printed, none is prescribed. Anything else is not the controlled interleaving:
 *                          INCONCLUSIVE, and GENERATION with it, never PASS (tas_race_order, TC-MOCK-066).
 *              GENERATION  commit before the write entry: the reseed hit a retained schedule, +2 in total (commit +1, L10 +1).
 *                          Write done before the commit: the reseed hit a CLEAN record, +1 in total.
 *              STATUS_OFFSET  after these lines: PHC_OFFSET_ADJUST +100 ms on this case's own, not yet hit commit, then the status as for
 *                          STATUS_SET (the +1 us step of META-001 is not measurable and follows another reseed, so it proves no status). A
 *                          race that did not commit, or that committed before the held write, leaves no such commit: INCONCLUSIVE.
 *              SETTLED     both operations ended within their bounds; otherwise INCONCLUSIVE. While one has not ended when the
 *                          cleanup starts (after a further bounded wait), CLEANUP and RESTORE are INCONCLUSIVE_RESTORATION at best,
 *                          a measured failure stays CLEANUP_FAILED, and a later case on this adapter is BLOCKED (TC-MOCK-067).
 *            TC-TASACT-META-003, a third complete run: the same interleaving, but the held reseed steps the PHC back (5 s) and BaseT had
 *            already passed on the old PHC, which refuses it (STATUS_INVALID_PARAMETER, TAS-DR-08); its STATUS_OFFSET steps back (-100 ms).
 *            Additional line:
 *              NEW_PHC     write before commit and the request COMMITTED: it was judged by the new PHC (tas_race_phc_used). A commit
 *                          before the write would have committed a passed BaseT: FAIL. No commit (the old PHC refused it):
 *                          INCONCLUSIVE, as WINDOW and GENERATION; never PASS.
 *            A Release driver does not serve the control: every line INCONCLUSIVE, never PASS.
 *            TC-TASACT-META-004, a fourth complete run (#357, #352 R1 L10; lifecycle facts of #364): a FilterRestart of this adapter
 *            (IOCTL_FILTER_RESTART_ONE_INSTANCE on the one instance that carries its interface GUID) while a schedule is retained.
 *              COMMIT      the versioned HOLD committed, GET_TAS_STATE ARMED, a valid non-zero pair. Without it the later lines have no
 *                          prerequisite: BLOCKED, nothing is triggered.
 *              INIT_READY  control: INIT_DEVICE on the second bound instance of the READY adapter, STATUS_SUCCESS, the PHC measured running
 *                          before and after without a reset: +0. A PHC that was not read or did not run is no control: INCONCLUSIVE.
 *              CONTROL_BEFORE  the query before the restart: this commit RETAINED in its context with the generation after the commit,
 *                          no snapshot reason, next NONE, the slot PENDING or past BaseT UNKNOWN with LINK_EVENTS_UNOBSERVED alone
 *                          (tas_ev_control_retained). Otherwise INCONCLUSIVE, and STATUS_RESTART judges nothing.
 *              RESTART     Pause +1, Restart +1, Pause/Restart generation +1, no attach and no detach, the same non-zero epoch
 *                          (tas_lifecycle_outcome, TC-MOCK-015), and its end: hw_read READ again after the Restart entry (the query gate
 *                          reopens only after a successful bring-up). The counters move on entry and show no end; the trigger's own result
 *                          is no evidence. Otherwise INCONCLUSIVE (tas_restart_stage, TC-MOCK-070).
 *              RESEED      the PHC ran before and after and went below its last value (tas_phc_reset): measured, not concluded from the
 *                          bring-up. Otherwise INCONCLUSIVE. Who reset it is not separated (#348).
 *              GENERATION  only with RESTART (its end included) and RESEED: exactly +1 (one event, the reset; the Pause has no step of
 *                          its own). Without a shown end a later write may still follow, so the value is printed and not judged; a failed
 *                          bring-up is therefore not covered here.
 *              STATUS_RESTART  the Pause class (#365 decision 2026-11-26 B: FilterPause counts, whatever its reason; the return of
 *                          FilterRestart ends nothing): with CONTROL_BEFORE and RESTART (its end included), the reply after the Restart and
 *                          two further replies each S1 UNKNOWN/UNKNOWN, reasons 0, with EVENT_UNRECONCILED (12.4, 12.10). A reply without it
 *                          is FAIL. The answer is the Pause's only when FilterStatus was not entered on this context from before the
 *                          control to after the last reply (a link indication gives the same answer, META-007); otherwise INCONCLUSIVE
 *                          (tas_ev_pause_phase). The PHC reset is not required for it and is judged apart (RESEED, GENERATION, RECORD_RESTART).
 *              RECORD_RESTART  with RESTART and RESEED: the commit no longer RETAINED, the committed schedule and its (possible) bracket
 *                          kept, one epoch, next commit NONE: otherwise FAIL. Its state from the reply's own registers against the
 *                          committed schedule (tas_status_match): R1 PHC_DISCONTINUOUS, R2 also HW_MISMATCH; without that comparison
 *                          INCONCLUSIVE (tas_ev_record_reset, PR #528 review). Without RESTART and RESEED: INCONCLUSIVE.
 *              ONCE        only with a shown end: two further queries, +0.
 *              STALE_VIEW  only with RESTART and RESEED: an ACTIVATE with the pair from before the event must be refused STATE_CONFLICT.
 *                          Both refusals complete STATUS_INVALID_DEVICE_STATE, so the #505 record of this arm and this op id decides
 *                          (tas_stale_view). Nothing is written in either case (the record is ARMED). Release: INCONCLUSIVE.
 *              NEW_CONTEXT after the owned NIC cycle: an epoch that differs from the old one (compared, never assumed), generation 1 and
 *                          record CLEAN, although attach and its restart reset the PHC again (no retained schedule: no step).
 *            TC-TASACT-META-005, a fifth complete run (#369, Debug only; the approved exception is stated at m5_restore): the STATUS oracle of
 *            --hold and the driver's answer under a real deviation of one compared register.
 *              COMMIT      a HOLD of its own, BaseT at least 3 s ahead.
 *              GUARD       a query of its own, reads only: this commit's pair, ARMED, PENDING and RETAINED, nine registers (STQT, ENDQT,
 *                          QBVCYCLET) read through the bound handle equal to the query, the PHC at least 1.5 s before BaseT. Anything
 *                          missing: INCONCLUSIVE and nothing is written.
 *              DEVIATION   ENDQT3.END_TIME 400 -> 450 ms, read back, present in the reference query and in the judged one, nothing else
 *                          changed. REG_RESTORE: the exact raw value back and read; otherwise CLEANUP_FAILED or
 *                          INCONCLUSIVE_RESTORATION, whatever the NIC cycle recovers later. HANDLE (also META-006): the accesses' own duplicate of
 *                          the bound handle closed once, after they ended; still open: INCONCLUSIVE_RESTORATION.
 *              GENERATION, GENERATION_RESTORED   +0, measured.
 *              R2          the driver: 6/0x8, next 7/0x1000, commit 4, record kept, in both queries.
 *              ORACLE_SLOT, ORACLE_NEXT   the oracle on these replies: a correct R2 answer is no positive control and no failure.
 *              CONTROL     after the restoration: 3/0x0, next 1/0x0, commit 2.
 *              ORACLE_RESTORED_SLOT, _NEXT   the oracle with the deviated query as the one after the commit: PASS.
 *            PENDING or NONE accepted against a deviation needs a driver that answers wrongly: not reachable here, offline only.
 *            TC-TASACT-META-006, a sixth complete run (#369, PR #524 review, Debug only; the extension is stated at m5_restore): the abort path
 *            of META-005 on hardware after the write ended. Its own COMMIT, GUARD and DEVIATION as META-005; with the deviation confirmed a
 *            second thread calls what the console handler calls.
 *              ABORT_ORDER  the write ended before the abort was called, the abort before the restoration.
 *              ABORT_ONE    one restoration, on the abort's thread; the case takes its result.
 *              REG_RESTORE  as META-005. CONTROL, GENERATION_RESTORED: the driver's answer after it.
 *              NO_REWRITE   one deviation write; a further change of the same record is refused (its accesses are counters); ENDQT3 raw twice.
 *              ABORT_SETTLED  the abort's thread ended, nothing is open; otherwise INCONCLUSIVE_RESTORATION, and CLEANUP and RESTORE cannot PASS.
 *            Not shown: an abort before or during the write (TC-MOCK-077 only), the delivery of a console signal, the end of a process.
 *            TC-TASACT-META-007, a seventh complete run (#350, #362; the MDIO restart approved 2026-11-26 for this case, see run_meta_link): a
 *            link change without a detach under a retained schedule. COMMIT (HOLD, BaseT 40 s ahead) and GUARD (this commit PENDING, the link
 *            connected and stable, #472's PHY checks on a handle proven bound, PHC at least 35 s before BaseT); then one BMCR restart.
 *              CONTROL_BEFORE  PENDING 3/0x0, next NONE, snapshot 0, before the write.
 *              LINK_EVENT, CONTEXT  the OS saw the link down and up after the write; one epoch and generation, no attach, detach, pause or
 *                          restart, no PHC reset. Otherwise INCONCLUSIVE and the status lines judge nothing.
 *              BEFORE_BASET, PAST_BASET  every reply after the link is back, and two past BaseT: S1 UNKNOWN with EVENT_UNRECONCILED, slot
 *                          reasons 0 (#362, #365 12.4/12.10). The transition itself is printed, not judged.
 *              LINK_RESTORE  link, rates and PHY as before (CLEANUP_FAILED / INCONCLUSIVE_RESTORATION); the owned NIC cycle follows anyway.
 *            The trigger is sent when no send is outstanding, waited for within bounds, never withheld because of it. It only schedules the
 *            restart: until the END of the restart was observed it counts as an open operation, so CLEANUP and RESTORE cannot PASS before
 *            (TC-MOCK-068, TC-MOCK-070).
 *   --phc-hold-control  case TC-TASACT-HOLDCTL-001 (#505): the Debug-only one-shot PHC reseed hold control
 *            (IOCTL_AVB_DEBUG_PHC_RESEED_HOLD, 0x0017A3C4) on every adapter advertising INTEL_CAP_BASIC_1588, through independent
 *            handles each bound to that adapter. Lines: UNBOUND (STATUS_INVALID_DEVICE_STATE), MALFORMED (exact refusals, state
 *            unchanged), ARM (new arm id and identity; a second ARM STATUS_DEVICE_BUSY), HOLD (a PHC_OFFSET_ADJUST on its own handle
 *            is observed HOLDING, then performs its real write and returns STATUS_SUCCESS; driver markers strictly ordered),
 *            ONESHOT, DISARM, EXPIRY, ACTIVATE_ARRIVAL (TSN_TAS adapters: an ACTIVATE with a zero metadata pair arriving while
 *            armed is recorded with its op id and STATE_CONFLICT, no commit) and CLEANUP (PHC steps compensated; TRGTTIML0/H0 that
 *            differ from the pre-state - the I226 changes them at every PHC_OFFSET_ADJUST, observed 2026-12-03 - written back to
 *            their pre-state values through the Debug-only WRITE_REGISTER at the offsets the snapshot reports; then verified
 *            independently: snapshot registers read VALID before and after unchanged, the PHC on its course - the rate measured
 *            from REGISTER_DERIVED V2 samples before the first mutation, plus the completed own steps (#505 r13) - within
 *            1 ms, a readable control state neither ARMED nor HOLDING; a measured deviation is CLEANUP_FAILED, anything unmeasured
 *            INCONCLUSIVE). After CLEANUP, independent of its result and each with its own prerequisites (#505 2026-12-03):
 *            ACCESS_HOLDCTL (ARM and QUERY on a read-only bound handle STATUS_ACCESS_DENIED with no output, the control state
 *            unchanged); CMP_UNHELD and CMP_HELD (the same PHC_OFFSET_ADJUST +10 ms without and with a hold of the case's own
 *            arm, each from its own proven starting state - control neither ARMED nor HOLDING, hardware PHC running at a measured
 *            rate - reached by at most one own NIC cycle; status, control markers, worker completion and the physical PHC effect and
 *            rate on separate lines, judged only from REGISTER_DERIVED V2 cross-timestamps (#340; another time source is reported,
 *            never judged as the PHC) against conservative intervals from the measured QPC brackets (#505 r6: the bracket also
 *            bounds the rate's denominator); its own compensation, its own register baseline with TRGTTIML0/H0 written back as
 *            in CLEANUP, and its own independent verification in _CLEANUP; #505 r7: bounded V2 measurement samples on a third
 *            bound handle - before the request, during the confirmed hold (held case) and right after it returned - printed as
 *            phase evidence, never a verdict; #505 r8: the Debug driver's record of the request, read by QUERY version 2 before and
 *            after it, set between those samples); TEARDOWN_ARMED and TEARDOWN_HOLDING (the case's own arm, unused or holding its own reseed,
 *            torn down by the bounded NIC cycle of this adapter). The teardown lines themselves are judged only from the driver's
 *            teardown record (Debug-only action TEARDOWN, #505 r4): the control state and a marker taken where the detach of the
 *            context starts its remove-lock drain, and the arm's evidence after that drain returned, for the case's own (epoch, arm
 *            id); user-mode times and configured timeouts are no evidence of it; the observed parts are separate lines (_OBSERVED, _CYCLE, _WORKER, _RESOURCES, _NEW_CONTEXT) and each
 *            case has its own final verification (_CLEANUP: adapter back and bound, hardware PHC running, control neither ARMED nor
 *            HOLDING). A new context after the cycle is told apart by its epoch (arm ids restart per context) and must start IDLE
 *            with no hold. These cycles detach the filter and reset the PHC. Diagnostic anchors also read TRGTTIML0/H0 and TSAUXC
 *            from the snapshot and report the PHC against the pre-test rate: evidence only, never a verdict. PAUSE_ARMED (#505
 *            2026-12-07): the case's own unused arm across a Pause and Restart of its filter instance without detach (the META-004
 *            trigger); the published contract ends an unused arm only by DISARM, consumption, expiry or teardown, so it must stay the
 *            same unused arm, then be consumed by the case's own request (lines _OBSERVED, _LIFECYCLE, PAUSE_ARMED, _RESTART, _CONSUMED,
 *            _CLEANUP). The bring-up's end, on every adapter: the restart's own Debug initialization record (#412 mechanism, a
 *            record-only session of the case armed before its trigger: origin RESTART, site BRINGUP, result 0, nothing in flight),
 *            and on TSN_TAS adapters also the TAS query reading registers again. PAUSE_HOLDING (#505 2026-12-07): the same
 *            trigger during the case's own active hold (2000 ms) of its own PHC_OFFSET_ADJUST; the Pause's entry is bracketed by two
 *            HOLDING queries of the same (epoch, arm, hold begin) around the statistics read that counted it, and the hold must run its
 *            course and end with the request's real result (lines _OBSERVED, _LIFECYCLE, _OVERLAP, _WORKER, _RESOURCES, PAUSE_HOLDING,
 *            _CLEANUP). S3 and unload are not exercised here. Against a Release driver (GET_VERSION, decided at run time:
 *            Release test builds do not define NDEBUG) the line RELEASE_ABSENT requires STATUS_INVALID_DEVICE_REQUEST and every
 *            other line is INCONCLUSIVE, never PASS. This is
 *            the control's own verification, not the #357 F1/F2 race result.
 *   --fault-versioned  TEST-TASACT-FAULT-001 (#482, Verifies #357 and #352), cases TC-TASACT-FAULT-001-F1 and -F2 on the 144-byte
 *            version-1 AVB_TAS_OP_REQUEST on IOCTL_AVB_TAS_ACTIVATE_80C (0x0017A030): HOLD, the bound NET_LUID, a distinct non-zero
 *            client_op_id, generation and epoch from the test's own query (0 printed "(not reported)", never fabricated),
 *            AVB_TAS_F_ACCEPT_UNVERIFIED (#362/#351/#365: it authorizes execution of an unqualified HOLD control, not
 *            HARDWARE_VERIFIED). The common numbered-write contract (#482): N = 1 is the first schedule write for every backend;
 *            no commit-write index is assumed. Per TAS adapter F1 then F2, each with its own handles, proved pre-state (recovered
 *            once by the owned NIC cycle when not proved), observer trial and owned NIC-cycle cleanup with its CLEANUP/RESTORE lines.
 *            A complete GET_VERSION reply classifies the driver: only a Debug driver gets a non-zero debug_fault (the Release
 *            refusal is #368's negative control, not claimed here); an unknown build sends nothing.
 *              METADATA    (both cases) the control needs a valid, current, non-zero generation/epoch pair from the test's own
 *                          pre-state query; without it the case is nonpassing (FAIL) and stays visible, whatever the request
 *                          completes with. The request is still sent with the query's values, never fabricated ones.
 *              F1  debug_fault = N 1, restore not failed (bit 8 clear):
 *                  COMPLETION  STATUS_IO_DEVICE_ERROR, Information 0 (FAILED_RESTORED 3 is the record's outcome; error completions
 *                              carry no output, record retrieval is #352/#379/#460 and not inferred from the status).
 *                  ROLLBACK    every measured restoration-set register equal to the test's own pre-state query; the record CLEAN
 *                              when restoration is established (#365 R8: a failure before the transmit-mode write preserves the
 *                              previous state if restoration is established). A measured difference is FAIL whatever else is
 *                              unread; a non-CLEAN record is FAIL once the registers establish restoration, or when no write was
 *                              attempted. (After a mode write reached hardware a later failure stays DIRTY even with matching
 *                              read-back, #362 decision 4 - not reachable with N = 1.)
 *                  GENERATION  advanced exactly once when reported before and after; 0 is not a value (INCONCLUSIVE).
 *              F2  debug_fault = N 1 | AVB_TAS_DEBUG_FAULT_RESTORE:
 *                  COMPLETION  STATUS_UNSUCCESSFUL, Information 0 (FAILED_NOT_RESTORED 4 is the record's outcome).
 *                  STATE       the record DIRTY (GET_TAS_STATE): the deliberately failed restore leaves restoration unestablished
 *                              (#365 R8, #362 decisions 4 and 5).
 *                  REFUSE      a further otherwise-valid HOLD (debug_fault 0, a new client_op_id) with the post-failure query's
 *                              metadata: STATUS_INVALID_DEVICE_STATE, Information 0, record and restoration set unchanged. #369's
 *                              rule: with reported metadata PASS; with generation or epoch 0 INCONCLUSIVE (NOT_CLEAN cannot be told
 *                              from STATE_CONFLICT); acceptance, output or a measured change FAIL.
 *            A STATUS_INVALID_DEVICE_STATE refusal (no output) of a request carrying the query's unreported metadata (generation or
 *            epoch 0) leaves only COMPLETION's fault-path attribution INCONCLUSIVE: 0 is never a valid value and is refused
 *            STATE_CONFLICT before any write (#352 L2, #365 13.6 D.1), so it does not show that the injected fault ran. The missing
 *            metadata stays the separate METADATA failure; with reported metadata that refusal is FAIL. A refusal never proves
 *            injection or rollback, and no generation advance is expected for a refusal before any write. #369's ambiguity rule
 *            applies to F2's subsequent REFUSE probe only.
 *            0x80C absent (STATUS_INVALID_DEVICE_REQUEST) is FAIL, never SKIP, and the experiment is not suppressed: every
 *            independently measurable result is still taken and reported, and a check whose fault path was not reached is
 *            INCONCLUSIVE (not exercised), never PASS, unless a measured change makes it FAIL. Coverage limits (#482): N = 1 only;
 *            no late-write, partial-schedule, PHC-recheck or read-back-failure control.
 *   --failure-retrieval  TEST-TAS-API-014 (#379, Verifies #352), the record of a real failed or refused operation, looked up by its
 *            client_op_id through IOCTL_AVB_TAS_QUERY_HW (#365 12.1/12.2; #352 AC1/AC2, its 2026-11-17 open-instance terminology, its
 *            store decision of 2026-11-26 and the #365 supplement of that day). Per TAS adapter two complete cases, each with the proved
 *            pre-state, observer trial and owned NIC-cycle cleanup of every mode:
 *            Case TC-TASAPI-014 (the hardware RED of dbbe3bd, Debug only): the originating open instance A (bound by NET_LUID) sends
 *            the versioned HOLD with a distinct non-zero client_op_id, the pre-state query's generation and epoch,
 *            AVB_TAS_F_ACCEPT_UNVERIFIED and #482 F1's debug_fault (N = 1: the first schedule write fails, restore not failed). A
 *            Release driver gets no request and the case is BLOCKED.
 *              OPERATION   the failure control: STATUS_IO_DEVICE_ERROR, Information 0, the next query in the same context with the
 *                          generation + 1 (a write was attempted, #352 R1 L7), every restoration-set register as before and the record
 *                          CLEAN: FAILED_RESTORED observed independently. PASS only then; a write-attempted failure with another
 *                          observation is INCONCLUSIVE (the record's result and fields are then not compared); no write-attempted failure
 *                          established: INCONCLUSIVE, and the lookups below are BLOCKED (no recording obligation is shown for that
 *                          outcome), except an observed disclosure on another instance (FAIL).
 *              Expected record (#352 decision, Debug F1): FAILED_RESTORED 3, STATUS_IO_DEVICE_ERROR, stage SCHEDULE_WRITE 11, hw_effect
 *                          RESTORED 3, op_flags WRITE_ATTEMPTED 0x2 only, no commit samples, the actual epoch and generation + 1.
 *            Case TC-TASAPI-014-STALE (Release-legal, Debug and Release):
 *              PRIOR       a real prior mutation of the test's own: the accepted HOLD (debug_fault 0) with the pre-state pair must
 *                          COMMIT (tas_one_commit, TC-MOCK-083; PR #536 review): raw STATUS_SUCCESS, the complete 144-byte reply with
 *                          bytes 0-135 as sent, reserved1 0, no output bit but bit 0, bit 0 as the pre-state query's tier_hold and the
 *                          sent acceptance require (tas_hold_out_expect, #365 R4), and the next query in the same context with exactly
 *                          the generation + 1 (the proved current pair). An error completion, also one that advanced the generation, a
 *                          malformed success, a wrong bit 0 or a success without a transition is FAIL; a missing measurement (status not
 *                          captured, a pair not reported, another epoch, more than one transition, the tier not reported) INCONCLUSIVE.
 *                          Not PASS: the stale request is not sent and the later lines are BLOCKED.
 *              COMPLETION  an otherwise valid request carrying the old generation and the current epoch: STATUS_INVALID_DEVICE_STATE,
 *                          Information 0, and the next query shows the pair unchanged. PASS only then; a success or another status is
 *                          FAIL; a refusal whose unchanged pair is not shown INCONCLUSIVE. NOT_CLEAN shares the status (the adapter is
 *                          armed by PRIOR); the record decides STATE_CONFLICT (R7: metadata before the clean state).
 *              Expected record: STATE_CONFLICT 12, STATUS_INVALID_DEVICE_STATE, stage METADATA 5, hw_effect NONE 1, op_flags 0, no
 *                          commit samples, the ACTUAL current epoch and generation (PRIOR's), never the stale request's generation.
 *            In both cases every lookup is judged by tests/ioctl/tas_lookup_eval.h (TC-MOCK-081):
 *              ORIGIN      the first query after the operation, on A, before any further mutation: FOUND is PASS; NOT_FOUND FAIL;
 *                          lookup_result NOT_IMPLEMENTED (no #352 store, nothing searched) SKIP_NOT_IMPLEMENTED, nonpassing; a failed
 *                          query INCONCLUSIVE; a reply not naming A's adapter INCONCLUSIVE; record bytes without FOUND, or
 *                          NOT_REQUESTED/undefined for a non-zero id, FAIL.
 *              CONTENT     with FOUND on A: client_op_id and net_luid as sent, the actual epoch and generation the test proved, result
 *                          and ntstatus as observed. A compared difference is FAIL; a value not established INCONCLUSIVE. Otherwise
 *                          BLOCKED.
 *              STAGE       with FOUND on A: operation ACTIVATE 1, stage, hw_effect and op_flags as expected above (#352 decision
 *                          2026-11-26), and the bracket: a value without its op_flags validity bit (fabricated timing) or a reversed
 *                          pair is FAIL. Otherwise BLOCKED.
 *              DUPLICATE   a handle duplicated from A (DuplicateHandle, the same file object, #352 2026-11-17): judged as A; FOUND with
 *                          a record other than A's is FAIL. Closed before the cleanup.
 *              INSTANCE    an independent CreateFile instance bound to the same adapter before the operation: NOT_FOUND is PASS, FOUND
 *                          FAIL (disclosure), NOT_IMPLEMENTED SKIP_NOT_IMPLEMENTED, a failed query INCONCLUSIVE.
 *              OTHER_ADAPTER  per other enumerated adapter, an instance bound to it: as INSTANCE. A refusal STATUS_NOT_SUPPORTED by an
 *                          adapter without INTEL_CAP_TSN_TAS is SKIP_UNSUPPORTED, not counted: no lookup happened there, so isolation is
 *                          not exercised on it (never relabelled NOT_FOUND); by an adapter advertising it FAIL.
 *              CLEANUP, RESTORE  as below (the owned NIC cycle, the restoration set against the pre-state query).
 *            Expected RED against a driver without the #352 store: TC-TASAPI-014 as at dbbe3bd; TC-TASAPI-014-STALE PRIOR and COMPLETION
 *            PASS, ORIGIN, DUPLICATE and INSTANCE SKIP_NOT_IMPLEMENTED, CONTENT and STAGE BLOCKED, OTHER_ADAPTER SKIP_UNSUPPORTED for
 *            adapters without TSN_TAS. Not covered: a failure after a mode write, inherited handles, a second process, eviction and id
 *            reuse, rebinding, cleanup and lifetime (#401), successful-operation records (#460). The stale refusal is not coverage of
 *            the Debug write/rollback path.
 *   --success-retrieval  TEST-TAS-API-020 (#460, Verifies #352), case TC-TASAPI-020: the record of a real successful operation, looked
 *            up by its client_op_id on its originating open instance (#352 2026-11-17 success-record scope and its store decision of
 *            2026-11-26; #365 supplement). Per TAS adapter one complete case with the proved pre-state, observer trial and owned
 *            NIC-cycle cleanup. The originating instance A sends the versioned HOLD with a distinct non-zero client_op_id, the
 *            pre-state query's generation and epoch, AVB_TAS_F_ACCEPT_UNVERIFIED and debug_fault 0 (Debug and Release); the test
 *            reads the PHC immediately before the request and after its first query.
 *              COMMIT      the success control, judged by tas_one_commit (PR #537 review): raw STATUS_SUCCESS, Information 144, bytes
 *                          0-135 as sent, reserved1 0, no output bit but bit 0, bit 0 as the pre-state query's tier_hold and the sent
 *                          acceptance require (tas_one_out_expect / tas_hold_out_expect, #365 R4: IMPLEMENTED_UNVERIFIED bit 0,
 *                          IMPLEMENTED_VERIFIED 0), and the first query in the same context with exactly the generation + 1. A measured
 *                          violation (error completion, malformed success, wrong bit 0, no transition) is FAIL; a missing measurement,
 *                          the tier not reported included, INCONCLUSIVE. Not PASS: the lookups are BLOCKED.
 *              ORIGIN, CONTENT, STAGE, DUPLICATE, INSTANCE, OTHER_ADAPTER  as --failure-retrieval (fr_judge_lookups). Expected record:
 *                          COMMITTED 0, STATUS_SUCCESS, the actual epoch and generation + 1, operation ACTIVATE 1, stage READBACK 15,
 *                          hw_effect PROGRAMMED 6, op_flags WRITE_ATTEMPTED|MODE_WRITTEN|COMMIT_ATTEMPTED|both validity bits (0x3E),
 *                          plus bit 0 exactly when the reply's out_flags bit 0 shows that acceptance acted (0x3F).
 *              BRACKET     with FOUND: both validity bits, phc_before_commit_ns <= phc_after_commit_ns, both inside the test's own
 *                          readings around the request; a missing bit or a value outside is FAIL; readings missing or a PHC step
 *                          between them INCONCLUSIVE. Otherwise BLOCKED.
 *              ATTRIBUTED  with FOUND: the first query's current_commit is compared with the record only when attributed to this
 *                          exact operation (same epoch, exactly the generation after it, RETAINED): then the brackets must be equal.
 *                          Not attributed: INCONCLUSIVE, nothing compared (#352: a later adapter state needs attribution).
 *              DUPID_ORIGIN, DUPID_SHARED, DUPID_RECORD, DUPID_PAIR  duplicate refusal of the retained id (#352 store decision
 *                          2026-11-26 item 3: the key is (originating file object, client_op_id); a duplicate completes
 *                          STATUS_DUPLICATE_OBJECTID, Information 0, with no new record and no alteration of the first operation;
 *                          duplicated handles share the instance). With FOUND and the record re-read unchanged immediately before:
 *                          the request exactly as first sent (a copy taken before the call, so the output buffer never feeds it:
 *                          the same client_op_id, the now stale pre-operation generation) is sent again on the originating handle
 *                          (DUPID_ORIGIN) and on a handle duplicated from it (DUPID_SHARED). Each: exactly STATUS_DUPLICATE_OBJECTID
 *                          with Information 0; any other status is FAIL (STATE_CONFLICT would show the metadata check ran before the
 *                          step 1b admission). DUPID_RECORD: the query on the originating handle afterwards still FOUND and the record
 *                          byte-identical. DUPID_PAIR: that query's epoch and generation equal the ones read immediately before the
 *                          repeats (a write-attempted operation would have advanced the generation, #352 R1 L7); compared only when
 *                          both replies are valid and report a non-zero epoch and generation (0 = not reported), otherwise
 *                          INCONCLUSIVE naming the missing measurement; an unchanged pair does not show that no register was read.
 *                          A missing prerequisite is BLOCKED, a failed measurement
 *                          INCONCLUSIVE, never PASS. Active reservations, concurrency, eviction/reuse, rebinding, outstanding-request
 *                          lifetime and other adapters are not covered.
 *              FIFO_FILL, FIFO_EIGHT, FIFO_DUP, FIFO_NINTH, FIFO_REUSE, FIFO_MEMBERS, FIFO_PAIR  the eight-record FIFO and id reuse
 *                          (#352 store decision 2026-11-26, capacity and lifetime: eight completed records per open instance, the
 *                          oldest by publication order evicted when the ninth is published, an evicted id reusable). After the DUPID
 *                          lines, on the same originating instance h (opened fresh by run_adapter; no other ACTIVATE on it in this
 *                          mode), binding and context. Prerequisite: the committed record A re-read unchanged and a reported non-zero
 *                          pair (epoch, generation); otherwise all seven BLOCKED. Every further record comes from an observed
 *                          completion of the request exactly as first sent with a new distinct id: its stale expected_generation makes
 *                          it the qualified stale-generation refusal (TC-TASAPI-014-STALE), so nothing is programmed. Its record must
 *                          be STATE_CONFLICT 12, stage METADATA 5, hw_effect NONE 1, op_flags 0, the measured pair, its completion's
 *                          NTSTATUS.
 *                FIFO_FILL     B..H: each exactly 0xC0000184 with Information 0.
 *                FIFO_EIGHT    A..H all FOUND: A byte-identical to its first retrieval, B..H with the expected contents.
 *                FIFO_DUP      B repeated: exactly STATUS_DUPLICATE_OBJECTID, Information 0, and A..H still byte-identical.
 *                FIFO_NINTH    I published (0xC0000184, 0): A NOT_FOUND (all 0), B..H byte-identical, I with the expected contents.
 *                FIFO_REUSE    A's id sent again: admitted (exactly 0xC0000184, 0; a duplicate refusal is FAIL) and its new record
 *                              FOUND with the expected STATE_CONFLICT contents.
 *                FIFO_MEMBERS  then B NOT_FOUND (the oldest), C..I byte-identical, A the reused record.
 *                FIFO_PAIR     the reported non-zero pair before B and after the last lookup: equal (no write-attempted transition;
 *                              not the absence of register reads). Unreported or invalid: INCONCLUSIVE.
 *                          A step that does not pass BLOCKs the dependent lines (FIFO_PAIR is always measured); a failed query is
 *                          INCONCLUSIVE, never PASS. Record retention is not schedule state: the committed schedule stays until the
 *                          owned cleanup; an evicted record is no evidence about the adapter. Not covered: active reservations,
 *                          concurrent publication order, rebinding, outstanding-request lifetime, other adapters.
 *              INFLIGHT_HELD, INFLIGHT_DUP, INFLIGHT_ORIGINAL  duplicate refusal while the original is in flight (#352 store
 *                          decision 2026-11-26 item 3: a duplicate of an active reservation is refused without touching it). After the
 *                          FIFO lines, on a new open instance O of the same adapter and binding opened with FILE_FLAG_OVERLAPPED: the I/O
 *                          manager serializes the requests of a synchronous file object, so only through handles sharing an
 *                          asynchronous one can a second request reach the driver while the first is still in its handler. Debug only
 *                          (#505 hold control, as META-002): a PHC_OFFSET_ADJUST of +1 us is held with the TAS metadata order lock; the
 *                          original (the request as first sent with a new id: stale, so decided only under that lock, nothing
 *                          programmed) is admitted on O and waits; the identical request is then sent through a handle duplicated from O.
 *                INFLIGHT_HELD      the overlap, from the control's markers and the order of the test's own calls: the original's
 *                                   arrival marker (set only for an admitted request, after its reservation) observed while the hold
 *                                   is on; the first call after the duplicate returned still shows the hold on, no hold end and the
 *                                   original unfinished; the hold began before the arrival; finally RELEASED with the original's result
 *                                   STATE_CONFLICT (decided only under the lock, so published after the hold ended) in the same
 *                                   context. Anything not observed: INCONCLUSIVE, never PASS.
 *                INFLIGHT_DUP       the duplicate: exactly STATUS_DUPLICATE_OBJECTID, Information 0; any other completion is FAIL;
 *                                   refused while the overlap is not established: INCONCLUSIVE (it may have met a retained record).
 *                INFLIGHT_ORIGINAL  the original after the release: exactly 0xC0000184, Information 0; its id FOUND through the
 *                                   duplicated handle (O's store) with the stale-generation contents and its own completion's NTSTATUS
 *                                   (so the retrieved record carries the original's outcome, not the duplicate's). Epoch and generation
 *                                   are compared with the pair measured after the completion only when that pair is reported (non-zero)
 *                                   in the same context epoch as measured before the hold (the held reseed on the retained schedule
 *                                   steps the generation, #352 R1 L10); otherwise they are not established: INCONCLUSIVE, never taken
 *                                   from the request or from the record being judged. A compared field that differs is FAIL whatever
 *                                   else is missing. The lookup shows the original's record retrievable; it does not enumerate the store.
 *                          A NOT_FOUND lookup while the original is held is never used (outcome unknown). A missing prerequisite is
 *                          BLOCKED. Release, or a driver without the Debug flag: the hold trigger does not exist, so all three are
 *                          INCONCLUSIVE (an unexercised test path, no finding about Release). The original is a refusal decided
 *                          under the lock: a programming (committing) original in flight is not covered, nor concurrent eviction,
 *                          handle close while a request is in flight, rebinding, other adapters.
 *              INFLIGHT_ARM_OWNER  ownership control of the case's hold setup (PR #541 review r4757422318), before the case's real run:
 *                          a separate client (its own open instance of the same adapter) ARMs an unused hold control; the case's own
 *                          setup and cleanup then run unchanged as a control (its three lines printed as evidence only, never as
 *                          verdicts). The case's ARM must be refused STATUS_DEVICE_BUSY, nothing may be sent, and afterwards the separate
 *                          client's arm must be unchanged (ARMED, the same arm_id and armed marker, no hold begun); the separate client
 *                          then releases it itself. No PHC write. A changed arm is FAIL; an arm not set up BLOCKED; an unmeasured or
 *                          expired arm INCONCLUSIVE. Release: INCONCLUSIVE (Debug-only control). Concurrent re-arming is not covered.
 *              CLEANUP, RESTORE  the owned NIC cycle removes the committed schedule; restoration set against the pre-state query.
 *            Expected RED against a driver without the #352 store: COMMIT PASS, ORIGIN, DUPLICATE and INSTANCE SKIP_NOT_IMPLEMENTED,
 *            CONTENT, STAGE, BRACKET and ATTRIBUTED BLOCKED, OTHER_ADAPTER SKIP_UNSUPPORTED for adapters without TSN_TAS. The
 *            record's success is no hardware evidence of gate timing and never HARDWARE_VERIFIED (#460).
 *
 * Pre-state and setup (#369 "pre-state proved by the test itself through the TAS query"; #365 13.7, tests own setup): before
 * TAS_ACTIVATE the driver record is CLEAN (GET_TAS_STATE) and IOCTL_AVB_TAS_QUERY_HW returns a readable, clean reply (hw_read
 * READ, no register invalid, TSN mode off, both slots NONE, restoration COMPLETE). A pre-state that is not clean is not a veto:
 * the test recovers it once through its own NIC cycle, the recovery its cleanup uses, and proves it again. Only a pre-state
 * still not proved after that recovery is BLOCKED, with both observations printed. The proved reply is the restoration reference.
 * The recovery's own outcome is a separate SETUP line: CLEANUP_FAILED when the cycle did not complete or left observed residue
 * (record not CLEAN, or a readable query not clean), INCONCLUSIVE_RESTORATION when the state after it could not be measured. An
 * abort during the recovery cycle reports SETUP INCONCLUSIVE_RESTORATION with the operator action (report_abort): the recovery
 * is tracked from before the first disable call until its final state is verified or its failure recorded. A blocked adapter
 * does not stop the others; each runs its own setup and cleanup.
 *
 * Checks, each with its own verdict line <case>-<check>:
 *   ACCESS   a handle opened for reading only is refused TAS_ACTIVATE (FILE_WRITE_ACCESS, #362) and still serves GET_TAS_STATE.
 *            The request is invalid, so nothing is written even if the access check were missing.
 *   COMMIT   two bound handles race the same request: exactly one COMMITTED, the other BUSY or NOT_CLEAN (ADR-TSN-002).
 *   STATE    GET_TAS_STATE reports ARMED and the windows as the gate list it must report (#350, PR #397 review).
 *   REFUSE   a further activation on the armed adapter is NOT_CLEAN and changes no reported state.
 *   WIRE     tagged broadcast seen by the established wire observer (see OBSERVER), judged by tests/ioctl/tas_activate_eval.h against
 *            BaseT and the window.
 *   STATUS_* (#369 only, for #350) the schedule status from IOCTL_AVB_TAS_QUERY_HW, judged by tas_status_* in
 *            tests/ioctl/tas_activate_eval.h (TC-MOCK-071) against the published prerequisites only (#350, #365 12.2, 12.4, 12.7). The
 *            test measures each prerequisite itself: the COMMITTED reply, the PHC bracket on the right side of the requested BaseT, a
 *            PHC not below its value after the commit, TSN mode, windows and cycle as committed (the reply's own registers against the
 *            schedule, tas_status_match; not against an earlier reading), the same context and generation, and that
 *            the driver counted no status, PnP, pause, restart, attach or detach event with an unchanged link (that observation only: no
 *            complete event capture, no #472 EVENT). BLOCKED without a commit; a prerequisite or reply not measured is INCONCLUSIVE; an
 *            observed wrong or missing driver answer is FAIL. Neither a register readback nor BaseT having passed is evidence of an
 *            activation, and no line is HARDWARE_VERIFIED.
 *     STATUS_RECORD   before and past BaseT: current_commit RETAINED, the requested schedule, a bracket that is ordered, ends before
 *                     BaseT and lies between the test's own PHC readings around the race (C6).
 *                     Every line but STATUS_READONLY first asks whose reply it is: the committed request's epoch and its generation + 1.
 *                     In another context or generation a matching or deviating answer says nothing about this commit: INCONCLUSIVE.
 *     STATUS_PENDING  the query after REFUSE and LOOKUP, its bracket before BaseT: current PENDING without reasons.
 *     STATUS_ACTIVE   the first observable query with its bracket past BaseT (bounded wait, with or without a wire observer): the full
 *                     #369 requirement is INFERRED_ACTIVE without reasons. While K8 is not verified (TAS_STATUS_K8_VERIFIED, #472 EVENT)
 *                     #365 12.4 never returns it: then it is FAIL, and UNKNOWN only for LINK_EVENTS_UNOBSERVED is the published answer,
 *                     reported as the observed gap (SKIP_NOT_IMPLEMENTED, nonpassing; 12.6: this part stays not GREEN). A lost commit or
 *                     any other answer is FAIL. EVENT_UNRECONCILED is INCONCLUSIVE: no published rule sets or clears it.
 *     STATUS_NEXT     both queries: next NONE, no reasons, no CYCLE_MISMATCH, next_commit NONE (12.7, R1). QBVCYCLET_S is printed only.
 *                     Under a measured mismatch with the committed schedule (R2) PENDING, INFERRED_ACTIVE and next NONE are FAIL, the
 *                     correct R2 answer is INCONCLUSIVE (no positive control), any other answer FAIL. A comparison that cannot be
 *                     established is INCONCLUSIVE.
 *     STATUS_READONLY two queries in immediate succession, and across BaseT: generation and epoch unchanged.
 *   CLEANUP  the test's own NIC cycle ran and the adapter came back: primary cleanup, owned by this test.
 *   RESTORE  restoration as #361 states it (tas_act_restore in tests/ioctl/tas_activate_eval.h): restoration-set registers at
 *            baseline, TSN mode off, driver record clean, TX on the wire. The restoration set is DES-C-TAS-010 12.5's: the v1
 *            register set without DTXMXPKTSZ, BASET_L and BASET_H included. It is read back through IOCTL_AVB_TAS_QUERY_HW after the
 *            owned NIC cycle and compared register by register with the test's own pre-state reply, under the validity rule of
 *            test_tas_query_clean --restore (#377). Without a valid set before and after, the registers stay UNVERIFIED and
 *            restoration is at best INCONCLUSIVE_RESTORATION. It is never claimed from GET_TAS_STATE or from the driver's advisory
 *            restoration field. TX on the wire is judged only from tagged frames sendto accepted after the cycle (seen ratio,
 *            no long delay); unrelated captured traffic never decides it. Every attempt failing in sendto is an observed
 *            transmission failure; nothing attempted leaves the wire unmeasured. PHC continuity across the cycle is a separate
 *            evidence line, never a restoration input (#361).
 *   HOLD characterization  (--hold, evidence only, no verdict) the measurements a HOLD gate-window assertion needs: the raw
 *            tagged frames sent and seen by the capture after the activation (lost = sent - seen), the baseline's own sent/seen
 *            (the capture's loss before any mutation), sendto failures of both and the restoration class; and, only when every
 *            such frame was mapped to
 *            PHC time, the early, released, inside, near-edge and outside counts (otherwise reported unavailable, never as zeros).
 *            Limits, printed with it:
 *            the test cannot observe the driver's register write order (#365 13.5 records the source order); the capture is a
 *            passive, software-timestamped Npcap capture on the host clock through a switch, mapped to PHC time by two bracketed
 *            anchors; arrivals within TAS_ACT_EDGE_MARGIN_NS of an edge decide nothing; low frame rate (SEND_PERIOD_MS). So 0
 *            outside here does not by itself prove that no frame left outside a hardware window, and a WIRE PASS tolerates loss
 *            down to TAS_ACT_SEEN_MIN_PERCENT. These observations are not EG-02 qualification or a tier claim on their own.
 *
 * Schedule: 1 s cycle, one window 200 to 400 ms on all four queues, BaseT the first cycle boundary at least 1.5 s after the
 * PHC (or limits.min_margin_ns plus 500 ms when the query establishes a larger margin). That is the verified set of the E6
 * characterisation (LOCAL_DIAGNOSTIC, I226 0x125B REV_04, Debug), within the window rule of #357. Adapters are chosen by
 * INTEL_CAP_TSN_TAS; every TAS adapter runs (no fixed inventory: the identities are allocated from the driver's count).
 * OBSERVER (#369 amendment, #463): no fixed observer model and no execution veto. Every other enumerated adapter is tried,
 * without a count limit and one evidence line each, as the passive capture until one receives the baseline frames the adapter
 * under test sends. Without one, or without a link and an IPv4 address, WIRE and the cleanup's TX probe are not measured and the
 * other checks still run (no mode needs a connected link for its request: --fault's withdrawn legacy request is refused
 * whatever caller link speed it carries).
 * The PCI revision and the loaded driver image with its SHA256 are printed as evidence, never used for selection.
 *
 * Mutations: TAS_ACTIVATE, bounded broadcast UDP and ICMP on the adapter under test, and the NIC cycle of that adapter
 * (CM_Disable_DevNode / CM_Enable_DevNode), which resets its PHC. The cycle runs after every TAS_ACTIVATE issued, whatever
 * it returned, and once before it when the pre-state needs recovery; --phc-hold-control runs it twice per adapter (its
 * TEARDOWN_ARMED and TEARDOWN_HOLDING lines) and once more in CMP_UNHELD or CMP_HELD whose starting state is not proven. Dedicated IOCTLs only: no READ_REGISTER, no
 * WRITE_REGISTER, except --metadata-events SETUP_NOWRITE (SYSTIML/SYSTIMH through the Debug-only WRITE_REGISTER) and META-005, -006 (the
 * approved exception there, per run: nine READ_REGISTER, ENDQT3 written and restored); META-007 writes one BMCR auto-negotiation
 * restart through IOCTL_AVB_MDIO_WRITE (approved 2026-11-26); that mode also
 * sends SET_TIMESTAMP, PHC_OFFSET_ADJUST, SETUP_TAS, DISARM_TAS, SET_HW_TIMESTAMPING, INIT_DEVICE and one filter restart. Runs on Debug and Release drivers.
 *
 * Exit: 0 all passed, 1 any nonpassing verdict, 2 no adapter ran, 3 only BLOCKED.
 *
 * Verifies: #357
 * Verifies: #350
 */

#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winioctl.h>
#include <iphlpapi.h>
#include <netioapi.h>
#include <cfgmgr32.h>
#include <psapi.h>
#include <bcrypt.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>   /* fabs: #505 CMP_* measured uncertainties */
#include "../../include/avb_ioctl.h"
#include "../../include/intel_pci_ids.h"
#include "../ioctl/tas_activate_eval.h"
#include "../ioctl/owned_worker.h"         /* worker and storage ownership beyond a bounded wait (#505, PR #518) */
#include "../ioctl/owned_mutation.h"       /* META-005: the deviation and its restoration against an abort (#369, PR #524; TC-MOCK-077) */
#include "../ioctl/tas_activate_cases.h"   /* contained cases, selection, exit status (#487) */
#include "../ioctl/tas_lifecycle_eval.h"   /* instance lookup and lifecycle outcome of #364 (META-004) */
#include "../ioctl/tas_link_event_eval.h"   /* META-007: OS readings around a link change (#472, unchanged) */
#include "../ioctl/tas_link_status_eval.h"  /* META-007: the query after a link change, checked offline by TC-MOCK-078 */
#include "../ioctl/tas_lookup_eval.h"       /* --failure-retrieval: one #352 record lookup (#379), checked offline by TC-MOCK-081 */
#include "test_tas_activate_params.h"   /* generated from tests/Registry.json (#486 AC-16) */
typedef int NDIS_PARAMETER_TYPE;           /* a kernel type in structures of filteruser.h that this test does not use (as in #364) */
#include "../../src/filteruser.h"          /* IOCTL_FILTER_RESTART_ONE_INSTANCE, IOCTL_FILTER_ENUERATE_ALL_INSTANCES */
#include "../../include/avb_init_fault_dbg.h"   /* #505 PAUSE_*: the restart's initialization record of #412, used record-only */
#include "../common/avb_ntstatus.h"   /* exact NTSTATUS: STATUS_NOT_IMPLEMENTED and an unknown IOCTL share Win32 error 1 */
#include "../ioctl/link_phy_restart.h"     /* META-007: the guarded auto-negotiation restart (copy of #472's helpers) */
#include "tas_wire_observer.h"

#define DEVICE_NAME          "\\\\.\\IntelAvbFilter"
#define DRIVER_IMAGE         "intelavbfilter.sys"
#define NS_PER_MS            1000000LL
#define NS_PER_SEC           1000000000LL
#define CYCLE_NS             (1000LL * NS_PER_MS)
#define WINDOW_START_NS      (200LL * NS_PER_MS)
#define WINDOW_END_NS        (400LL * NS_PER_MS)
#define BASE_LEAD_NS         (1500LL * NS_PER_MS)    /* BaseT is the first cycle boundary at least this far ahead */
#define SEND_CYCLES_AFTER    3                       /* frames keep going until BaseT plus this many cycles and a half */
#define SEND_PERIOD_MS       50
#define SEND_BOUND_MS        AVB_PARAM_TASACT_SEND_BOUND_MS                   /* the send phase ends here even if the PHC cannot be read; covers the
                                                        largest admitted lead (LEAD_MAX_NS, C_ASSERT below the lead bounds) */
#define DRAIN_MS             AVB_PARAM_TASACT_DRAIN_MS                    /* longer than a closed interval, so held frames leave before the end */
#define PAYLOAD_BYTES        256
#define FRAME_OVERHEAD_BYTES 38u                     /* MTU plus header, FCS, preamble and gap: the frame on the wire */
#define BASELINE_MS          AVB_PARAM_TASACT_BASELINE_MS
#define ANCHOR_READS         5
#define FAULT_WRITE          13u                     /* HOLD's commit write, so everything before it reached the adapter */
#define UNGATED_DELAY_US     500000LL                /* after the cycle: a gate of this schedule holds most frames longer */
#define PHC_TOLERANCE_NS     (2 * NS_PER_SEC)
#include "tas_device_cycle.h"   /* DISABLE/ENABLE/RETURN_BOUND_MS, SETTLE_MS, TAS_CYCLE_PAUSE_MS, TAS_CYCLE_RETRY_MS: registry test parameters (#486 AC-16) */
#define FILETIME_TO_UNIX_US  11644473600000000LL
#define NET_CLASS_KEY        "SYSTEM\\CurrentControlSet\\Control\\Network\\{4D36E972-E325-11CE-BFC1-08002BE10318}\\"

/* #482: the common numbered-write contract - N = 1 is the first schedule write for every backend (published, not a commit index) */
#define FAULTV_FIRST_SCHEDULE_WRITE 1u

#define META_OFFSET_NS        1000LL                  /* --metadata-events: the PHC_OFFSET_ADJUST step (+1 us) */
#define META_SET_AHEAD_NS     NS_PER_SEC              /* --metadata-events: SET_TIMESTAMP to the current PHC + 1 s (forward) */
#define META_RACE_HOLD_MS     1000u                   /* META-002: the reseed is held this long; the ACTIVATE must arrive in it */

static RUN_MODE g_mode;
#define META_BACK_NS          (5 * NS_PER_SEC)        /* META-003: the held reseed steps the PHC back by this much */
#define META_STATUS_STEP_NS   (100LL * NS_PER_MS)     /* STATUS_OFFSET: a step that can be measured against wall time (META-003: back) */
static int g_meta_case;                              /* --metadata-events: 1 to 7 = META-001 to -007 (the run_adapter call in progress) */
static int g_fault_case;                             /* --fault-versioned: 1 = F1, 2 = F2 (the run_adapter call in progress) */
static int g_fr_case;                                /* --failure-retrieval: 1 = TC-TASAPI-014, 2 = -STALE (the run_adapter call in progress) */
static const char *g_case;
static int g_failed, g_blocked, g_ran;   /* g_ran: case executions (run_adapter calls); --fault-versioned runs F1 and F2 per adapter */
static int g_tas_adapters;                /* physical TAS-capable adapters run, counted once each (PR #489) */
static avb_u64 g_capture_luid;
static unsigned g_next_seq;
static LONGLONG g_send_us[WIRE_MAX_FRAMES];
static const AVB_ADAPTER_IDENTITY_REQUEST *g_all;   /* every validated identity: the observer candidates */
static UINT32 g_nall;
static BOOL g_cleanup_link_was_up = TRUE;            /* cleanup: the link before the test (an adapter down before is not a failure) */
static OWNED_OP *g_ops;                              /* operations this process issued in workers and has not seen end (key: NET_LUID) */
#define OPS_SETTLE_MS        ((unsigned)AVB_PARAM_TASACT_OPS_SETTLE_MS)                  /* further bounded wait per such operation when the cleanup starts */
static avb_u64 g_op_id;                              /* client_op_id of the next versioned request: non-zero, distinct */

#define LEAD_HEADROOM_NS     (500LL * NS_PER_MS)    /* test scheduling headroom above an established limits.min_margin_ns */
#define LEAD_MAX_NS          (60LL * NS_PER_SEC)    /* a reported margin needing more lead than this is not used (BLOCKED) */
/* PR #481: BaseT is at most LEAD_MAX_NS plus one cycle (rounding to a boundary) after the PHC read, so the send phase reaches
 * BaseT + SEND_CYCLES_AFTER cycles and a half within SEND_BOUND_MS for every admitted lead, and its frames, the observer
 * baseline and the cleanup's TX probe fit the capture's tag slots */
C_ASSERT((long long)SEND_BOUND_MS * NS_PER_MS >= LEAD_MAX_NS + CYCLE_NS + SEND_CYCLES_AFTER * CYCLE_NS + CYCLE_NS / 2);
C_ASSERT(SEND_BOUND_MS / SEND_PERIOD_MS + 1 + 2 * (BASELINE_MS / SEND_PERIOD_MS + 1) <= WIRE_MAX_FRAMES);

/* Non-negative while the test owns an unreported state change of an adapter: from its setup recovery NIC cycle until that
 * recovery is verified or its failure reported (g_pending_setup 1), and from TAS_ACTIVATE until the cleanup has reported */
static volatile LONG g_pending_adapter = -1;
static volatile LONG g_pending_did;
static volatile LONG g_pending_setup;
/* The run (#487): the selected cases, the one in progress (-1: none) and the results of the finished ones */
static BOOL g_selected[TAS_ACT_CASE_COUNT];
static int g_case_result[TAS_ACT_CASE_COUNT];
static volatile LONG g_case_pos = -1;

/* An unreported state change the case in progress owns: named, never dropped. TRUE when there was one */
static BOOL report_pending(void)
{
    LONG adapter = InterlockedExchange(&g_pending_adapter, -1);

    if (adapter >= 0 && InterlockedCompareExchange(&g_pending_setup, 0, 0) != 0) {
        printf("[INCONCLUSIVE_RESTORATION] %s-SETUP/adapter:%ld did=0x%04lX: test aborted during its setup recovery NIC cycle, before any "
               "TAS_ACTIVATE; the adapter may be left disabled; operator: NIC cycle of this adapter, then TC-TSNREG-001\n",
               g_case, adapter, g_pending_did);
        fflush(stdout);
    } else if (adapter >= 0) {
        printf("[INCONCLUSIVE_RESTORATION] %s-RESTORE/adapter:%ld did=0x%04lX: test aborted after TAS_ACTIVATE, its cleanup did not run; "
               "operator: NIC cycle of this adapter, then TC-TSNREG-001\n", g_case, adapter, g_pending_did);
        fflush(stdout);
    }
    return adapter >= 0;
}

static void report_abort(void)
{
    LONG pos = InterlockedExchange(&g_case_pos, -1);
    unsigned k;

    (void)report_pending();
    /* An ended process runs no further case: every selected one without a result is named, never silent */
    for (k = pos >= 0 ? (unsigned)pos : TAS_ACT_CASE_COUNT; k < TAS_ACT_CASE_COUNT; k++) {
        if (g_selected[k]) {
            printf("[INCONCLUSIVE] %s%s: %s: the program ended during case %s\n", g_tas_act_cases[k].case_id, g_tas_act_cases[k].arg,
                   k == (unsigned)pos ? "not completed" : "not executed", g_tas_act_cases[pos].arg);
            fflush(stdout);
        }
    }
}

/* ---- --metadata-events, TC-TASACT-META-005 (#369): the STATUS oracle of --hold under a real deviation of a compared register ----
 * EXCEPTION, approved by Q on 2026-11-25 for this case alone: the Debug-only generic READ_REGISTER / WRITE_REGISTER, one deviation of
 * ENDQT3.END_TIME at the generated SSOT offset and the restoration of its exact raw value. It is no permission for generic register writes in
 * regression tests. Extended by Q the same day by exactly one further run, TC-TASACT-META-006: the same deviation and restoration at the same
 * offset under its own guard, restored by the abort path from another thread. Nothing else is written: no mode, no cycle, no BaseT, no other bit of the register. Every access uses the one bound
 * handle of the case. Nothing is written unless every precondition below was measured. Once the write was sent the restoration runs on every
 * way out (also on Ctrl-C and on an unhandled exception); a process that is terminated from outside cannot restore, the NIC cycle is then owed.
 * An abort runs on another thread: it prevents a write that was not issued, or waits M5_ABORT_MS for the end of an issued one and restores only
 * then (owned_mutation.h). An end that was not seen stays INCONCLUSIVE_RESTORATION; the case itself still restores as long as it runs.
 * M5_ABORT_MS bounds the wait for the end of the write, not the restoration: that request is synchronous and has no bound of its own.
 * The accesses use a duplicate of the case's bound handle (the same file object and binding) that the change owns until all of them have ended:
 * the cleanup closes the case's own handle only. A duplicate still open then is named, and nothing is closed early to let the cycle pass.
 */
#define M5_LEAD_NS        (3 * NS_PER_SEC)        /* BaseT at least this far ahead of the commit */
#define M5_MARGIN_NS      (1500LL * NS_PER_MS)    /* PHC before BaseT immediately before the write: measured, never assumed from a duration */
#define M5_END_NS         450000000u              /* the deviated END_TIME of queue 3 (committed: WINDOW_END_NS, 400 ms) */
#define M5_REGS           9u
#define M5_ABORT_MS       ((unsigned)AVB_PARAM_TASACT_M5_ABORT_MS)                   /* an abort waits this long for the end of an issued write (a console close ends the process after 5 s) */

/* One run of META-005 or -006: its change, what it writes, what the restoration measured, and in which order. Never freed: an abort may hold it */
typedef struct M5_RUN {
    OWNED_MUTATION m;
    const char *case_id;
    HANDLE own;              /* value of the change's own handle, for the evidence only: the accesses read m.handle */
    avb_u64 luid;
    avb_u32 offset, raw, deviated, back, value;
    LONG wst, bst, write_st, read_st;
    volatile LONG seq, writes, restores;                             /* order of the events below; the two register writes sent */
    LONG write_end, abort_begin, restore_begin, restore_end;         /* their places in that order, 0: did not happen */
    DWORD write_tid, abort_tid, restore_tid;
    BOOL programmatic;                                               /* META-006: the abort is called by the case */
    volatile LONG abort;                                             /* OWNED_ABORT + 1 of that call */
    struct M5_RUN *next;
} M5_RUN;

static M5_RUN *volatile g_m5_runs;   /* every run of this process, the newest first */
static volatile LONG g_m5_stop;      /* a real abort came: nothing is issued any more, in no run */

static M5_RUN *m5_new(avb_u64 luid)
{
    M5_RUN *r = (M5_RUN *)calloc(1, sizeof(*r));

    if (r == NULL || !owned_mutation_prepare(&r->m)) {
        if (r != NULL) { owned_mutation_unprepare(&r->m); }
        free(r);
        return NULL;
    }
    r->case_id = g_case;
    r->luid = luid;
    r->wst = r->bst = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    r->m.stop = &g_m5_stop;
    r->m.ctx = r;
    r->next = g_m5_runs;
    InterlockedExchangePointer((PVOID volatile *)&g_m5_runs, r);
    return r;
}

/** TRUE when a deviation of this adapter or its restoration has not been seen to end: no final state can be judged */
static BOOL m5_pending(avb_u64 luid)
{
    M5_RUN *r;

    for (r = g_m5_runs; r != NULL; r = r->next) {
        if (r->luid == luid && owned_mutation_open(&r->m)) {
            return TRUE;
        }
    }
    return FALSE;
}

/** Evidence of the cleanup: what is still open on this adapter, and that its handle is kept */
static void m5_report_open(avb_u64 luid, const char *when)
{
    M5_RUN *r;

    for (r = g_m5_runs; r != NULL; r = r->next) {
        if (r->luid == luid && owned_mutation_open(&r->m)) {
            printf("    [EVIDENCE] %s, %s: the ENDQT3 deviation or its restoration is open (state %ld); the change's own handle is kept until it has "
                   "ended. The results of this cycle are as printed, nothing is closed for it\n", r->case_id, when, owned_mutation_state(&r->m));
        }
    }
}

#ifndef NDEBUG
static LONG m5_access(HANDLE h, DWORD code, avb_u32 offset, avb_u32 *value)
{
    AVB_REGISTER_REQUEST r;
    DWORD information = 0;
    LONG st;

    ZeroMemory(&r, sizeof(r));
    r.offset = offset;
    r.value = *value;
    st = avb_ioctl_ntstatus(h, code, &r, sizeof(r), &r, sizeof(r), &information);
    if (st == 0 && (information != (DWORD)sizeof(r) || r.status != 0 || r.offset != offset)) {
        st = (LONG)STATUS_UNSUCCESSFUL;
    }
    if (st == 0) {
        *value = r.value;
    }
    return st;
}

static void m5_write(void *ctx)
{
    M5_RUN *r = (M5_RUN *)ctx;
    avb_u32 v = r->deviated;

    InterlockedIncrement(&r->writes);
    r->write_tid = GetCurrentThreadId();
    r->wst = m5_access(r->m.handle, IOCTL_AVB_WRITE_REGISTER, r->offset, &v);
    r->write_end = InterlockedIncrement(&r->seq);
}

/** Back to the raw value read before the write, then read. Once, on one thread, after the write ended (owned_mutation.h) */
static LONG m5_restore(void *ctx)
{
    M5_RUN *r = (M5_RUN *)ctx;
    avb_u32 value = r->raw;

    InterlockedIncrement(&r->restores);
    r->restore_tid = GetCurrentThreadId();
    r->restore_begin = InterlockedIncrement(&r->seq);
    r->write_st = m5_access(r->m.handle, IOCTL_AVB_WRITE_REGISTER, r->offset, &value);
    value = 0;
    r->read_st = m5_access(r->m.handle, IOCTL_AVB_READ_REGISTER, r->offset, &value);
    r->value = value;
    r->restore_end = InterlockedIncrement(&r->seq);
    return r->read_st != 0 ? M5_RESTORE_UNREAD : (value == r->raw ? M5_RESTORE_VERIFIED : M5_RESTORE_DIFFERS);
}
#endif

/** The common abort path (console handler, exception filter, META-006): every run that did not reach its own restoration is named, and
 *  restored from here once its write has ended. META-006 calls it itself: its line is evidence there, not a verdict */
static void m5_abort(void)
{
    M5_RUN *r;

    for (r = g_m5_runs; r != NULL; r = r->next) {
        OWNED_ABORT a = owned_mutation_abort(&r->m, M5_ABORT_MS);
        LONG result = InterlockedCompareExchange(&r->m.restored, 0, 0);
        const char *tag = m5_abort_tag(a, result);

        if (r->programmatic) {
            InterlockedExchange(&r->abort, (LONG)a + 1);
        }
        if (a == OWNED_ABORT_NOTHING) {
            continue;
        }
        printf(r->programmatic ? "    [EVIDENCE] programmatic abort, not a verdict: %s %s-REG_RESTORE: " : "[%s] %s-REG_RESTORE: ", tag, r->case_id);
        if (a == OWNED_ABORT_PREVENTED) {
            printf("aborted before the ENDQT3 deviation was sent: it is not sent any more\n");
        } else if (a == OWNED_ABORT_RESTORED) {
            printf("aborted with the ENDQT3 deviation sent and ended; write 0x%08lX, read 0x%08lX value 0x%08X (raw before 0x%08X); operator: NIC cycle of "
                   "this adapter\n", (unsigned long)r->write_st, (unsigned long)r->read_st, r->value, r->raw);
        } else {
            printf("aborted with the ENDQT3 deviation sent; the end of the write or of its restoration was not seen within %u ms: not restored by the "
                   "abort (raw before 0x%08X); operator: NIC cycle of this adapter\n", M5_ABORT_MS, r->raw);
        }
    }
    fflush(stdout);
}

/** A real abort: the process is ending */
static void m5_end(void)
{
    InterlockedExchange(&g_m5_stop, 1);
    m5_abort();
}

/* META-007: from before the MDIO restart until LINK_RESTORE has reported */
static volatile LONG g_m7_adapter = -1;
static volatile LONG g_m7_did;

static void m7_report_abort(void)
{
    LONG adapter = InterlockedExchange(&g_m7_adapter, -1);

    if (adapter >= 0) {
        printf("[INCONCLUSIVE_RESTORATION] %s-LINK_RESTORE/adapter:%ld did=0x%04lX: aborted after the auto-negotiation restart; link and PHY were not "
               "checked afterwards and the owned NIC cycle did not run. Operator: check the link state and speed, NIC cycle this adapter\n",
               g_case, adapter, g_m7_did);
        fflush(stdout);
    }
}

static BOOL WINAPI on_console_ctrl(DWORD type) { (void)type; m5_end(); m7_report_abort(); report_abort(); return FALSE; }
static LONG WINAPI on_crash(EXCEPTION_POINTERS *info) { (void)info; m5_end(); m7_report_abort(); report_abort(); return EXCEPTION_CONTINUE_SEARCH; }

/* One verdict line. Nonpassing tags count as failures, BLOCKED separately */
static void verdict(const char *tag, const char *check, UINT32 adapter, avb_u16 did, const char *reason)
{
    printf("[%s] %s-%s/adapter:%u did=0x%04X%s%s\n", tag, g_case, check, adapter, did, reason ? ": " : "", reason ? reason : "");
    fflush(stdout);
    if (strcmp(tag, "BLOCKED") == 0) {
        g_blocked++;
    } else if (strcmp(tag, "PASS") != 0) {
        g_failed++;
    }
}

static LONGLONG host_us(void)
{
    FILETIME ft;
    ULARGE_INTEGER t;

    GetSystemTimePreciseAsFileTime(&ft);
    t.LowPart = ft.dwLowDateTime;
    t.HighPart = ft.dwHighDateTime;
    return (LONGLONG)(t.QuadPart / 10) - FILETIME_TO_UNIX_US;
}

static HANDLE open_device(DWORD access)
{
    return CreateFileA(DEVICE_NAME, access, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
}

static BOOL identity_at(HANDLE h, UINT32 index, AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    DWORD br = 0;
    ZeroMemory(id, sizeof(*id));
    id->version = AVB_ADAPTER_IDENTITY_VERSION;
    id->index = index;
    return DeviceIoControl(h, IOCTL_AVB_GET_ADAPTER_IDENTITY, id, sizeof(*id), id, sizeof(*id), &br, NULL);
}

static BOOL bind_luid(HANDLE h, avb_u64 luid)
{
    AVB_OPEN_BY_LUID_REQUEST bind = {0};
    DWORD br = 0;
    bind.version = AVB_OPEN_BY_LUID_VERSION;
    bind.net_luid = luid;
    return DeviceIoControl(h, IOCTL_AVB_OPEN_ADAPTER_BY_LUID, &bind, sizeof(bind), &bind, sizeof(bind), &br, NULL);
}

static HANDLE open_bound(DWORD access, avb_u64 luid)
{
    HANDLE h = open_device(access);
    if (h != INVALID_HANDLE_VALUE && !bind_luid(h, luid)) {
        CloseHandle(h);
        return INVALID_HANDLE_VALUE;
    }
    return h;
}

static BOOL read_state(HANDLE h, AVB_TAS_STATE *s)
{
    DWORD br = 0;
    ZeroMemory(s, sizeof(*s));
    return DeviceIoControl(h, IOCTL_AVB_GET_TAS_STATE, s, sizeof(*s), s, sizeof(*s), &br, NULL) && s->status == 0;
}

static BOOL read_phc(HANDLE h, long long *phc)
{
    AVB_CLOCK_CONFIG c;
    DWORD br = 0;
    ZeroMemory(&c, sizeof(c));
    if (!DeviceIoControl(h, IOCTL_AVB_GET_CLOCK_CONFIG, &c, sizeof(c), &c, sizeof(c), &br, NULL) || c.status != 0) {
        return FALSE;
    }
    *phc = (long long)c.systim;
    return TRUE;
}

static BOOL read_stats(HANDLE h, AVB_DRIVER_STATISTICS *s)
{
    DWORD br = 0;
    ZeroMemory(s, sizeof(*s));
    return DeviceIoControl(h, IOCTL_AVB_GET_STATISTICS, s, sizeof(*s), s, sizeof(*s), &br, NULL);
}

static BOOL read_if(avb_u64 luid, MIB_IF_ROW2 *row)
{
    ZeroMemory(row, sizeof(*row));
    row->InterfaceLuid.Value = luid;
    return GetIfEntry2(row) == NO_ERROR;
}

/** The tightest of a few bracketed PHC reads: host midpoint and PHC, the line anchor for capture times */
static BOOL take_anchor(HANDLE h, TAS_ACT_ANCHOR *a, const char *label)
{
    LONGLONG best = -1;
    int i;

    for (i = 0; i < ANCHOR_READS; i++) {
        LONGLONG before = host_us(), after;
        long long phc;
        if (!read_phc(h, &phc)) {
            continue;
        }
        after = host_us();
        if (best < 0 || after - before < best) {
            best = after - before;
            a->host_us = before + (after - before) / 2;
            a->phc_ns = phc;
        }
    }
    if (best < 0) {
        ZeroMemory(a, sizeof(*a));
        printf("    anchor %s: unavailable (all PHC reads failed)\n", label);
        return FALSE;
    }
    printf("    anchor %s: hostUs=%lld phcNs=%lld bracketUs=%lld\n", label, a->host_us, a->phc_ns, best);
    return TRUE;
}

/** Finds the adapter's IPv4 address, and whether another adapter keeps the machine reachable */
static BOOL find_addressing(avb_u64 luid, IN_ADDR *ipv4, BOOL *other_link)
{
    ULONG size = 32 * 1024;
    IP_ADAPTER_ADDRESSES *list = (IP_ADAPTER_ADDRESSES *)malloc(size), *a;
    BOOL found = FALSE;

    *other_link = FALSE;
    if (list == NULL || GetAdaptersAddresses(AF_INET, GAA_FLAG_INCLUDE_GATEWAYS, NULL, list, &size) != NO_ERROR) {
        free(list);
        return FALSE;
    }
    for (a = list; a != NULL; a = a->Next) {
        if (a->Luid.Value == luid) {
            if (a->FirstUnicastAddress != NULL) {
                *ipv4 = ((SOCKADDR_IN *)a->FirstUnicastAddress->Address.lpSockaddr)->sin_addr;
                found = TRUE;
            }
        } else if (a->OperStatus == IfOperStatusUp && a->FirstGatewayAddress != NULL) {
            *other_link = TRUE;
        }
    }
    free(list);
    return found;
}

static SOCKET open_tx_socket(IN_ADDR ipv4)
{
    SOCKADDR_IN local = {0};
    BOOL on = TRUE;
    SOCKET sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    DWORD start = GetTickCount();

    local.sin_family = AF_INET;
    local.sin_addr = ipv4;
    if (sock == INVALID_SOCKET || setsockopt(sock, SOL_SOCKET, SO_BROADCAST, (const char *)&on, sizeof(on)) != 0) {
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        return INVALID_SOCKET;
    }
    while (bind(sock, (SOCKADDR *)&local, sizeof(local)) != 0) {
        if (GetTickCount() - start >= RETURN_BOUND_MS) {
            closesocket(sock);
            return INVALID_SOCKET;
        }
        Sleep(TAS_CYCLE_RETRY_MS);
    }
    return sock;
}

#define SEND_OK        1    /* sendto accepted the frame: it has a sequence number and a send time */
#define SEND_FAILED    0    /* sendto failed: an observed failure to transmit (g_last_send_error) */
#define SEND_NO_SLOT   (-1) /* no capture slot left (WIRE_MAX_FRAMES): nothing was attempted, nothing measured */

static int g_last_send_error;

/** One tagged broadcast frame; its host send time is kept by sequence number. Returns SEND_OK, SEND_FAILED or SEND_NO_SLOT */
static int send_tagged(SOCKET sock, unsigned nonce)
{
    static unsigned char payload[PAYLOAD_BYTES];
    SOCKADDR_IN peer = {0};

    if (g_next_seq >= WIRE_MAX_FRAMES) {
        return SEND_NO_SLOT;
    }
    peer.sin_family = AF_INET;
    peer.sin_port = htons(TAS_WIRE_UDP_PORT);
    peer.sin_addr.s_addr = INADDR_BROADCAST;
    tas_wire_fill(payload, sizeof(payload), nonce, g_next_seq);
    g_send_us[g_next_seq] = host_us();
    if (sendto(sock, (const char *)payload, (int)sizeof(payload), 0, (SOCKADDR *)&peer, sizeof(peer)) == SOCKET_ERROR) {
        g_last_send_error = WSAGetLastError();
        return SEND_FAILED;
    }
    g_next_seq++;
    return SEND_OK;
}

/** Sends for ms, drains, and returns how many of these frames the observer saw. sent: frames sendto accepted; failed: sendto
 *  failures; delayed: seen later than UNGATED_DELAY_US */
static unsigned send_window(SOCKET sock, unsigned nonce, DWORD ms, unsigned *sent, unsigned *failed, unsigned *delayed)
{
    unsigned first = g_next_seq, seq, seen = 0;
    DWORD start = GetTickCount();

    *delayed = 0;
    *failed = 0;
    while (GetTickCount() - start < ms) {
        if (send_tagged(sock, nonce) == SEND_FAILED) {
            (*failed)++;
        }
        Sleep(SEND_PERIOD_MS);
    }
    Sleep(DRAIN_MS);
    *sent = g_next_seq - first;
    for (seq = first; seq < g_next_seq; seq++) {
        if (g_wire_seen[seq] != 0) {
            seen++;
            if (g_wire_rx_us[seq] - g_send_us[seq] > UNGATED_DELAY_US) {
                (*delayed)++;
            }
        }
    }
    return seen;
}

/** Image and SHA256 of the driver Windows has loaded: the runner's System32 hash may name another file (#357 HIL record) */
static void driver_provenance(void)
{
    LPVOID bases[1024];
    DWORD needed = 0, i;
    char name[MAX_PATH], path[MAX_PATH * 2];

    if (!EnumDeviceDrivers(bases, sizeof(bases), &needed)) {
        printf("    [EVIDENCE] loaded driver image: unknown (EnumDeviceDrivers error %lu)\n", GetLastError());
        return;
    }
    for (i = 0; i < needed / sizeof(bases[0]); i++) {
        if (GetDeviceDriverBaseNameA(bases[i], name, sizeof(name)) == 0 || _stricmp(name, DRIVER_IMAGE) != 0 ||
            GetDeviceDriverFileNameA(bases[i], name, sizeof(name)) == 0) {
            continue;
        }
        if (_strnicmp(name, "\\SystemRoot\\", 12) == 0) {
            char root[MAX_PATH];
            GetWindowsDirectoryA(root, sizeof(root));
            sprintf_s(path, sizeof(path), "%s\\%s", root, name + 12);
        } else {
            strcpy_s(path, sizeof(path), name);
        }
        {
            BCRYPT_ALG_HANDLE alg = NULL;
            BCRYPT_HASH_HANDLE hash = NULL;
            unsigned char digest[32], buf[65536];
            HANDLE f = CreateFileA(path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, 0, NULL);
            DWORD got = 0;
            BOOL ok = f != INVALID_HANDLE_VALUE && BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, NULL, 0) == 0 &&
                      BCryptCreateHash(alg, &hash, NULL, 0, NULL, 0, 0) == 0;
            int k;

            while (ok) {
                if (!ReadFile(f, buf, sizeof(buf), &got, NULL)) {
                    ok = FALSE;
                    break;
                }
                if (got == 0) { break; }
                ok = BCryptHashData(hash, buf, got, 0) == 0;
            }
            ok = ok && BCryptFinishHash(hash, digest, sizeof(digest), 0) == 0;
            printf("    [EVIDENCE] loaded driver image: %s sha256=", path);
            for (k = 0; ok && k < 32; k++) { printf("%02X", digest[k]); }
            printf("%s\n", ok ? "" : "unreadable");
            if (hash != NULL) { BCryptDestroyHash(hash); }
            if (alg != NULL) { BCryptCloseAlgorithmProvider(alg, 0); }
            if (f != INVALID_HANDLE_VALUE) { CloseHandle(f); }
        }
        return;
    }
    printf("    [EVIDENCE] loaded driver image: %s is not loaded\n", DRIVER_IMAGE);
}

typedef struct { DEVINST inst; BOOL enable; CONFIGRET result; } CM_CALL;

static DWORD WINAPI cm_thread(LPVOID arg)
{
    CM_CALL *call = (CM_CALL *)arg;
    call->result = call->enable ? CM_Enable_DevNode(call->inst, 0) : CM_Disable_DevNode(call->inst, 0);
    return 0;
}

/** One device-node call with a bound: a stalled disable must end in a verdict, not a hung test */
static BOOL cm_bounded(DEVINST inst, BOOL enable, DWORD bound_ms)
{
    CM_CALL *call = (CM_CALL *)calloc(1, sizeof(*call));
    HANDLE thread;
    BOOL ok;

    if (call == NULL) {
        return FALSE;
    }
    call->inst = inst;
    call->enable = enable;
    call->result = CR_FAILURE;
    thread = CreateThread(NULL, 0, cm_thread, call, 0, NULL);
    if (thread == NULL) {
        free(call);
        return FALSE;
    }
    if (WaitForSingleObject(thread, bound_ms) != WAIT_OBJECT_0) {
        CloseHandle(thread);   /* call must outlive the worker thread; leaked on purpose */
        printf("    %s did not return within %lu ms\n", enable ? "CM_Enable_DevNode" : "CM_Disable_DevNode", bound_ms);
        return FALSE;
    }
    CloseHandle(thread);
    printf("    %s result=0x%08X\n", enable ? "CM_Enable_DevNode" : "CM_Disable_DevNode", (unsigned)call->result);
    ok = (call->result == CR_SUCCESS);
    free(call);
    return ok;
}

/** NET_LUID to exactly this adapter's device node, never by model or name. Prints the instance, which carries the revision */
static BOOL find_devinst(avb_u64 luid, DEVINST *inst)
{
    NET_LUID l;
    GUID guid;
    char key[256], pnp[512];
    DWORD size = sizeof(pnp);

    l.Value = luid;
    if (ConvertInterfaceLuidToGuid(&l, &guid) != NO_ERROR) {
        return FALSE;
    }
    sprintf_s(key, sizeof(key), NET_CLASS_KEY "{%08lX-%04X-%04X-%02X%02X-%02X%02X%02X%02X%02X%02X}\\Connection",
              guid.Data1, guid.Data2, guid.Data3, guid.Data4[0], guid.Data4[1], guid.Data4[2], guid.Data4[3],
              guid.Data4[4], guid.Data4[5], guid.Data4[6], guid.Data4[7]);
    if (RegGetValueA(HKEY_LOCAL_MACHINE, key, "PnPInstanceId", RRF_RT_REG_SZ, NULL, pnp, &size) != ERROR_SUCCESS) {
        return FALSE;
    }
    printf("    [EVIDENCE] device instance: %s\n", pnp);
    return CM_Locate_DevNodeA(inst, pnp, CM_LOCATE_DEVNODE_NORMAL) == CR_SUCCESS;
}

/** Waits until the adapter is back with the same identity and a handle is bound to it */
static HANDLE wait_for_adapter(const AVB_ADAPTER_IDENTITY_REQUEST *want)
{
    DWORD start = GetTickCount();

    while (GetTickCount() - start < RETURN_BOUND_MS) {
        HANDLE h = open_device(GENERIC_READ | GENERIC_WRITE);
        if (h != INVALID_HANDLE_VALUE) {
            AVB_ADAPTER_IDENTITY_REQUEST id;
            UINT32 i, count = 1;
            for (i = 0; i < count && identity_at(h, i, &id); i++) {
                count = id.count;
                if (id.net_luid == want->net_luid && id.device_id == want->device_id &&
                    memcmp(id.mac, want->mac, sizeof(id.mac)) == 0 && bind_luid(h, want->net_luid)) {
                    return h;
                }
            }
            CloseHandle(h);
        }
        Sleep(TAS_CYCLE_RETRY_MS);
    }
    return INVALID_HANDLE_VALUE;
}

static const char *result_name(avb_u32 r)
{
    switch (r) {
    case AVB_TAS_ACT_COMMITTED:           return "COMMITTED";
    case AVB_TAS_ACT_INVALID:             return "INVALID";
    case AVB_TAS_ACT_NOT_CLEAN:           return "NOT_CLEAN";
    case AVB_TAS_ACT_FAILED_RESTORED:     return "FAILED_RESTORED";
    case AVB_TAS_ACT_FAILED_NOT_RESTORED: return "FAILED_NOT_RESTORED";
    case AVB_TAS_ACT_BASE_PASSED:         return "BASE_PASSED";
    case AVB_TAS_ACT_COMMITTED_UNTIMED:   return "COMMITTED_UNTIMED";
    case AVB_TAS_ACT_BUSY:                return "BUSY";
    default:                              return "UNKNOWN";
    }
}

typedef struct {
    HANDLE h, go;
    AVB_TAS_ACTIVATE_REQUEST r;
    BOOL ok;
    DWORD error;
} ACT_CALL;

static BOOL activate(HANDLE h, AVB_TAS_ACTIVATE_REQUEST *r, DWORD *error)
{
    DWORD br = 0;
    *error = ERROR_SUCCESS;
    if (!DeviceIoControl(h, IOCTL_AVB_TAS_ACTIVATE_LEGACY_FN71, r, sizeof(*r), r, sizeof(*r), &br, NULL)) {
        *error = GetLastError();
        return FALSE;
    }
    return TRUE;
}

static DWORD WINAPI act_thread(LPVOID arg)
{
    ACT_CALL *c = (ACT_CALL *)arg;
    (void)WaitForSingleObject(c->go, INFINITE);
    c->ok = activate(c->h, &c->r, &c->error);
    return 0;
}

static void print_call(const char *label, BOOL ok, DWORD error, const AVB_TAS_ACTIVATE_REQUEST *r)
{
    printf("    %s: ok=%d win32=%lu result=%s(%u) status=0x%08X phcAtCommit=%llu\n", label, ok, error,
           ok ? result_name(r->result) : "-", ok ? r->result : 0, ok ? r->status : 0, ok ? r->phc_at_commit_ns : 0ULL);
}

static void build_request(AVB_TAS_ACTIVATE_REQUEST *r, avb_u32 pre, long long base, avb_u32 mbps, avb_u32 frame)
{
    unsigned q;

    ZeroMemory(r, sizeof(*r));
    r->version = AVB_TAS_ACTIVATE_VERSION;
    r->pre_activation = pre;
    r->base_time_ns = (avb_u64)base;
    r->cycle_ns = (avb_u32)CYCLE_NS;
    r->link_mbps = mbps;
    r->max_frame_bytes = frame;
    for (q = 0; q < AVB_TAS_QUEUES; q++) {
        r->window_start_ns[q] = (avb_u32)WINDOW_START_NS;
        r->window_end_ns[q] = (avb_u32)WINDOW_END_NS;
    }
}

/** What GET_TAS_STATE must report for the request: closed, open on queues 0 to 3, closed. Written out, not derived */
static BOOL state_matches(const AVB_TAS_STATE *s, long long base)
{
    unsigned i;
    BOOL ok = s->armed == AVB_TAS_STATE_ARMED && s->config.base_time_s == (uint64_t)(base / NS_PER_SEC) &&
              s->config.base_time_ns == (uint32_t)(base % NS_PER_SEC) && s->config.cycle_time_s == 1 && s->config.cycle_time_ns == 0 &&
              s->config.gate_states[0] == 0x00 && s->config.gate_durations[0] == (uint32_t)WINDOW_START_NS &&
              s->config.gate_states[1] == 0x0F && s->config.gate_durations[1] == (uint32_t)(WINDOW_END_NS - WINDOW_START_NS) &&
              s->config.gate_states[2] == 0x00 && s->config.gate_durations[2] == (uint32_t)(CYCLE_NS - WINDOW_END_NS);
    for (i = 3; i < 8; i++) {
        ok = ok && s->config.gate_states[i] == 0 && s->config.gate_durations[i] == 0;
    }
    return ok;
}

static void print_state(const char *label, const AVB_TAS_STATE *s)
{
    unsigned i;
    printf("    GET_TAS_STATE %s: armed=%u base=%llu.%09u cycle=%u.%09u gcl=", label, s->armed, (unsigned long long)s->config.base_time_s,
           s->config.base_time_ns, s->config.cycle_time_s, s->config.cycle_time_ns);
    for (i = 0; i < 8; i++) {
        printf("%s0x%02X/%u", i ? "," : "", s->config.gate_states[i], s->config.gate_durations[i]);
    }
    printf("\n");
}

/* ---- IOCTL_AVB_TAS_QUERY_HW read-back (#365 12.1-12.5). The same rules as tests/hardware/test_tas_query_clean.c (PRESTATE and
 *      --restore, #368/#377), written again here for this test's pre-state and restoration rather than shared ---- */
typedef struct { LONG status; DWORD got; AVB_TAS_QUERY_HW_REQUEST q; } QUERY_READ;

/** One query on a bound handle: in = version, size, lookup id 0. Keeps the raw NTSTATUS and IoStatus.Information */
static void query(HANDLE h, QUERY_READ *r)
{
    ZeroMemory(r, sizeof(*r));
    r->q.version = AVB_TAS_QUERY_VERSION;
    r->q.size = (avb_u32)sizeof(r->q);
    r->status = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_QUERY_HW, &r->q, sizeof(r->q), &r->q, sizeof(r->q), &r->got);
}

/** A reply whose fields mean something: STATUS_SUCCESS with the full reply */
static BOOL query_valid(const QUERY_READ *r)
{
    return r->status == 0 && r->got == sizeof(r->q) && r->q.version == AVB_TAS_QUERY_VERSION && r->q.size == sizeof(r->q);
}

/** hw_read READ and no register invalid */
static BOOL query_readable(const QUERY_READ *r)
{
    return query_valid(r) && r->q.hw_read == AVB_TAS_HWREAD_READ && r->q.regs.read_failed == 0;
}

static BOOL query_clean(const QUERY_READ *r)
{
    return query_readable(r) && r->q.hw_mode == AVB_TAS_HWMODE_OFF && r->q.current_status == AVB_TAS_ST_NONE &&
           r->q.next_status == AVB_TAS_ST_NONE && r->q.restoration == AVB_TAS_RESTORE_COMPLETE;
}

static void print_query(const char *label, const QUERY_READ *r)
{
    const AVB_TAS_QUERY_HW_REQUEST *q = &r->q;
    const AVB_TAS_REGS *g = &q->regs;
    int i;

    printf("    [EVIDENCE] query %s: ntstatus=0x%08lX information=%lu\n", label, (unsigned long)r->status, r->got);
    if (!query_valid(r)) {
        printf("    query %s: no valid reply, its fields are not reported\n", label);
        return;
    }
    printf("    query %s: hw_read=%u hw_mode=%u current=%u/0x%X next=%u/0x%X snapshot=0x%X restoration=%u flags=0x%X link=%u "
           "epoch=%llu gen=%llu phc=[%llu, %llu]\n", label, q->hw_read, q->hw_mode, q->current_status, q->current_reasons,
           q->next_status, q->next_reasons, q->snapshot_reasons, q->restoration, q->flags, q->link_speed_mbps, q->context_epoch,
           q->generation, q->phc_before_ns, q->phc_after_ns);
    printf("    regs %s: TQAVCTRL=0x%08X BASET_L=0x%08X BASET_H=0x%08X QBVCYCLET=0x%08X QBVCYCLET_S=0x%08X DTXMXPKTSZ=0x%08X "
           "read_failed=0x%X consistency=0x%X\n", label, g->tqavctrl, g->baset_l, g->baset_h, g->qbvcyclet, g->qbvcyclet_s,
           g->dtxmxpktsz, g->read_failed, g->consistency);
    for (i = 0; i < 4; i++) {
        printf("    regs %s: q%d STQT=0x%08X ENDQT=0x%08X TXQCTL=0x%08X\n", label, i, g->stqt[i], g->endqt[i], g->txqctl[i]);
    }
}

/* read_failed bits 0 to 16 of AVB_TAS_REGS (include/avb_ioctl.h): the restoration set of DES-C-TAS-010 12.5. DTXMXPKTSZ is
 * bit 17 and not a restoration input; the PHC bracket is not an input either. The rule of test_tas_query_clean --restore (#377) */
#define TAS_RESTORATION_SET_BITS ((1u << 17) - 1u)

/** The reply observed every restoration-set register: hw_read READ, or PARTIAL because only DTXMXPKTSZ or a PHC read failed */
static BOOL restoration_set_valid(const QUERY_READ *r)
{
    return query_valid(r) && (r->q.hw_read == AVB_TAS_HWREAD_READ || r->q.hw_read == AVB_TAS_HWREAD_PARTIAL) &&
           (r->q.regs.read_failed & TAS_RESTORATION_SET_BITS) == 0;
}

static unsigned reg_differs(const char *name, int queue, avb_u32 before, avb_u32 after)
{
    if (before == after) {
        return 0;
    }
    if (queue < 0) {
        printf("    [EVIDENCE] restoration set: %s before=0x%08X after=0x%08X\n", name, before, after);
    } else {
        printf("    [EVIDENCE] restoration set: %s%d before=0x%08X after=0x%08X\n", name, queue, before, after);
    }
    return 1;
}

/** The restoration set of DES-C-TAS-010 12.5: the v1 register set without DTXMXPKTSZ, BASET_L and BASET_H included. Counts and
 *  prints every register that differs between the two replies */
static unsigned restoration_set_differing(const AVB_TAS_REGS *a, const AVB_TAS_REGS *b)
{
    unsigned n = 0;
    int i;

    n += reg_differs("TQAVCTRL", -1, a->tqavctrl, b->tqavctrl);
    n += reg_differs("BASET_L", -1, a->baset_l, b->baset_l);
    n += reg_differs("BASET_H", -1, a->baset_h, b->baset_h);
    n += reg_differs("QBVCYCLET", -1, a->qbvcyclet, b->qbvcyclet);
    n += reg_differs("QBVCYCLET_S", -1, a->qbvcyclet_s, b->qbvcyclet_s);
    for (i = 0; i < 4; i++) {
        n += reg_differs("STQT", i, a->stqt[i], b->stqt[i]);
        n += reg_differs("ENDQT", i, a->endqt[i], b->endqt[i]);
        n += reg_differs("TXQCTL", i, a->txqctl[i], b->txqctl[i]);
    }
    return n;
}

/** The restoration set register by register (PR #484 r4626979931): every register whose read_failed bit is clear in both valid
 *  replies is compared and each difference printed and counted; every other register is counted and printed as unread. A
 *  register unread in one reply never suppresses the comparison of the others. Without two valid replies all 17 are unread */
static void restoration_set_compare(const QUERY_READ *a, const QUERY_READ *b, unsigned *differing, unsigned *unread)
{
    static const char *const names[17] = { "TQAVCTRL", "BASET_L", "BASET_H", "QBVCYCLET", "QBVCYCLET_S", "STQT0", "STQT1", "STQT2",
                                           "STQT3", "ENDQT0", "ENDQT1", "ENDQT2", "ENDQT3", "TXQCTL0", "TXQCTL1", "TXQCTL2", "TXQCTL3" };
    avb_u32 va[17], vb[17], failed;
    unsigned bit;
    int i;

    *differing = 0;
    *unread = 0;
    if (!query_valid(a) || !query_valid(b)) {
        *unread = 17;
        printf("    [EVIDENCE] restoration set: no valid query reply %s, none of the 17 registers measured\n",
               query_valid(a) ? "after" : "before");
        return;
    }
    va[0] = a->q.regs.tqavctrl; va[1] = a->q.regs.baset_l; va[2] = a->q.regs.baset_h; va[3] = a->q.regs.qbvcyclet;
    va[4] = a->q.regs.qbvcyclet_s;
    vb[0] = b->q.regs.tqavctrl; vb[1] = b->q.regs.baset_l; vb[2] = b->q.regs.baset_h; vb[3] = b->q.regs.qbvcyclet;
    vb[4] = b->q.regs.qbvcyclet_s;
    for (i = 0; i < 4; i++) {
        va[5 + i] = a->q.regs.stqt[i];   vb[5 + i] = b->q.regs.stqt[i];
        va[9 + i] = a->q.regs.endqt[i];  vb[9 + i] = b->q.regs.endqt[i];
        va[13 + i] = a->q.regs.txqctl[i]; vb[13 + i] = b->q.regs.txqctl[i];
    }
    failed = (a->q.regs.read_failed | b->q.regs.read_failed) & TAS_RESTORATION_SET_BITS;
    for (bit = 0; bit < 17; bit++) {
        if (failed & (1u << bit)) {
            (*unread)++;
            printf("    [EVIDENCE] restoration set: %s unread (%s%s%s), not compared\n", names[bit],
                   (a->q.regs.read_failed & (1u << bit)) ? "before" : "", ((a->q.regs.read_failed & b->q.regs.read_failed) & (1u << bit)) ? " and " : "",
                   (b->q.regs.read_failed & (1u << bit)) ? "after" : "");
        } else if (va[bit] != vb[bit]) {
            (*differing)++;
            printf("    [EVIDENCE] restoration set: %s before=0x%08X after=0x%08X\n", names[bit], va[bit], vb[bit]);
        }
    }
}

/**
 * Primary cleanup and restoration: NIC cycle, then everything this test can observe without raw register access. Closes h.
 * Restoration follows #361 (tas_act_restore): schedule registers, TSN mode, driver record and the wire decide it; the PHC is
 * reported separately and never decides it. The restoration set (DES 12.5, BASET_L/H included) and the TSN mode are read back
 * through IOCTL_AVB_TAS_QUERY_HW after the cycle and compared with the test's own pre-state reply (before); without a valid set on
 * both sides they are unmeasured and restoration cannot be COMPLETE.
 */
static TAS_ACT_RESTORE_CLASS cleanup_and_verify(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, IN_ADDR ipv4,
                               const AVB_DRIVER_STATISTICS *stats_before, long long phc_before, LARGE_INTEGER qpc_before,
                               const QUERY_READ *before)
{
    TAS_ACT_RESTORE_EVIDENCE e;
    TAS_ACT_RESTORE_CLASS restore;
    DEVINST inst = 0;
    HANDLE fresh;
    MIB_IF_ROW2 row;
    DWORD start;
    BOOL link_up = FALSE, attach = FALSE;
    long long phc_after = 0, wall_ns = 0;

    ZeroMemory(&e, sizeof(e));
    e.phc = TAS_ACT_PHC_UNMEASURED;
    printf("\n  --- Primary cleanup: NIC cycle of this adapter ---\n");
    /* The cleanup judges a final state only when no operation of this test can still change it. The cycle runs either way: it is the
     * recovery, bounded, and an open operation may hold the disable back */
    e.operations_pending = !owned_ops_settled(&g_ops, id->net_luid, OPS_SETTLE_MS) || m5_pending(id->net_luid);
    if (e.operations_pending) {
        printf("    [EVIDENCE] an operation of this test on this adapter has not been observed to end: whatever is measured below is not final\n");
    }
    m5_report_open(id->net_luid, "before the NIC cycle");
    if (find_devinst(id->net_luid, &inst)) {
        CloseHandle(h);   /* an open bound handle must not hold the adapter context across the detach */
        h = INVALID_HANDLE_VALUE;
        e.cycle_completed = cm_bounded(inst, FALSE, DISABLE_BOUND_MS);
        if (e.cycle_completed) {
            Sleep(TAS_CYCLE_PAUSE_MS);
            e.cycle_completed = cm_bounded(inst, TRUE, ENABLE_BOUND_MS);
        } else {
            printf("    enable not attempted: the disable did not complete and may still be pending in Windows\n");
        }
    }
    if (h != INVALID_HANDLE_VALUE) {
        CloseHandle(h);
    }
    fresh = e.cycle_completed ? wait_for_adapter(id) : INVALID_HANDLE_VALUE;
    e.adapter_returned = (fresh != INVALID_HANDLE_VALUE);
    m5_report_open(id->net_luid, "after the NIC cycle");
    InterlockedExchange(&g_pending_adapter, -1);
    switch (tas_act_cycle(&e)) {
    case TAS_ACT_RESTORE_COMPLETE:
        verdict("PASS", "CLEANUP", index, id->device_id, NULL);
        break;
    case TAS_ACT_RESTORE_UNVERIFIED:
        verdict("INCONCLUSIVE_RESTORATION", "CLEANUP", index, id->device_id,
                "the NIC cycle ran and the adapter returned, but an operation of this test had not been observed to end before it and may still "
                "change the state. Operator: NIC cycle once it ends, then TC-TSNREG-001");
        break;
    default:
        verdict("CLEANUP_FAILED", "CLEANUP", index, id->device_id,
                "the NIC cycle did not complete or the adapter did not return; a timed-out disable may still be "
                "pending in Windows. Operator: NIC cycle once it ends, then TC-TSNREG-001");
        break;
    }

    if (e.adapter_returned) {
        AVB_DRIVER_STATISTICS stats_after;
        AVB_TAS_STATE s;

        start = GetTickCount();
        while (GetTickCount() - start < RETURN_BOUND_MS) {
            if (read_if(id->net_luid, &row) && row.OperStatus == IfOperStatusUp) {
                link_up = TRUE;
                break;
            }
            Sleep(TAS_CYCLE_RETRY_MS);
        }
        Sleep(SETTLE_MS);
        if (read_stats(fresh, &stats_after)) {   /* the statistics live in the adapter context: lower means a new one */
            attach = stats_after.IoctlCount < stats_before->IoctlCount;
            printf("    IoctlCount %llu -> %llu\n", stats_before->IoctlCount, stats_after.IoctlCount);
        }
        if (read_state(fresh, &s)) {
            e.driver_clean = (s.armed == AVB_TAS_STATE_CLEAN);
            print_state("after the cycle", &s);
        } else {
            printf("    GET_TAS_STATE after the cycle: unreadable\n");
        }
        {   /* Read back through the TAS query and compared with the test's own pre-state reply, register by register; never
             * assumed, and never taken from the driver's advisory restoration field */
            QUERY_READ after;
            query(fresh, &after);
            print_query("after the cycle", &after);
            e.regs_measured = restoration_set_valid(&after) && restoration_set_valid(before);
            if (e.regs_measured) {
                e.regs_differing = restoration_set_differing(&before->q.regs, &after.q.regs);
                e.tsn_mode_off = after.q.hw_mode == AVB_TAS_HWMODE_OFF;
                printf("    [EVIDENCE] restoration set (DES 12.5, BASET_L/H included): %u of 17 registers differ from the pre-state query\n",
                       e.regs_differing);
            } else {
                printf("    [EVIDENCE] restoration set after the cycle: UNVERIFIED, no valid restoration set in the query before and after the cycle\n");
            }
            if (query_valid(&after) && query_valid(before) && !(after.q.regs.read_failed & ~TAS_RESTORATION_SET_BITS) &&
                after.q.regs.dtxmxpktsz != before->q.regs.dtxmxpktsz) {
                printf("    [EVIDENCE] DTXMXPKTSZ before=0x%08X after=0x%08X: outside the restoration set (DES 12.5), reported only\n",
                       before->q.regs.dtxmxpktsz, after.q.regs.dtxmxpktsz);
            }
        }
        if (read_phc(fresh, &phc_after)) {
            LARGE_INTEGER now, freq;
            QueryPerformanceCounter(&now);
            QueryPerformanceFrequency(&freq);
            wall_ns = (long long)((double)(now.QuadPart - qpc_before.QuadPart) * 1e9 / (double)freq.QuadPart);
            e.phc = tas_act_phc(TRUE, phc_after - phc_before, wall_ns, PHC_TOLERANCE_NS);
        }
        if (!link_up && !g_cleanup_link_was_up) {   /* no link before the test and none after: the wire is not measured */
            e.tx_probed = FALSE;
            printf("    TX after the cycle: not measured, the link was down before the test as well\n");
        } else if (!link_up) {
            e.tx_probed = TRUE;   /* the link was up before the test: no link now is an observed failure, not a gap */
            e.tx_on_wire = FALSE;
            printf("    TX after the cycle: link did not come back within %d ms\n", RETURN_BOUND_MS);
        } else {
            SOCKET sock = open_tx_socket(ipv4);
            unsigned nonce = GetTickCount() ^ (GetCurrentProcessId() << 8), sent = 0, failed = 0, delayed = 0, seen;
            LONG captured = 0, from_target = 0;
            BOOL attempted = sock != INVALID_SOCKET && g_capture_luid != 0;   /* no capture without an established observer */
            int observers = attempted ? wire_start(id->net_luid, g_capture_luid, id->mac, nonce, ipv4) : 0;

            if (observers != 0) {
                seen = send_window(sock, nonce, BASELINE_MS, &sent, &failed, &delayed);
                wire_counts(&captured, &from_target);
                wire_stop();
                printf("    TX after the cycle: sent=%u sendFailed=%u seen=%u delayedOver%lldms=%u captured=%ld\n", sent, failed, seen,
                       UNGATED_DELAY_US / 1000, delayed, captured);
                if (sent != 0) {
                    /* The ratio means something only for frames this test sent; unrelated captured traffic never decides it */
                    e.tx_probed = captured != 0;
                    e.tx_on_wire = (unsigned long long)seen * 100 >= (unsigned long long)sent * TAS_ACT_SEEN_MIN_PERCENT && delayed == 0;
                } else if (failed != 0) {
                    e.tx_probed = TRUE;   /* every attempt failed in sendto: an observed failure to transmit, not a gap */
                    e.tx_on_wire = FALSE;
                    printf("    TX after the cycle: every one of %u sends failed (last WSA error %d): observed transmission failure\n",
                           failed, g_last_send_error);
                } else {
                    e.tx_probed = FALSE;  /* nothing was attempted (no capture slot left): the wire was not measured */
                    e.tx_on_wire = FALSE;
                    printf("    TX after the cycle: not measured, no tagged frame was attempted (capture capacity)\n");
                }
            } else {
                if (attempted) {
                    wire_stop();   /* zero observers: wire_start may still have started its ICMP worker */
                }
                printf("    TX after the cycle: not probed, %s\n", sock == INVALID_SOCKET ? "no socket" : "no established observer");
            }
            if (sock != INVALID_SOCKET) { closesocket(sock); }
        }
        CloseHandle(fresh);
    }
    printf("    evidence: cycle=%d returned=%d attach=%d driverClean=%d regsMeasured=%d regsDiffering=%u tsnOff=%d link=%d txProbed=%d "
           "txOnWire=%d opsPending=%d\n", e.cycle_completed, e.adapter_returned, attach, e.driver_clean, e.regs_measured, e.regs_differing,
           e.tsn_mode_off, link_up, e.tx_probed, e.tx_on_wire, e.operations_pending);
    restore = tas_act_restore(&e);
    /* A separate outcome (#361): the cycle reseeds the PHC, which is reported, not judged as restoration */
    printf("    [EVIDENCE] PHC across the cleanup: %s (before=%lld after=%lld wallNs=%lld)\n", tas_act_phc_name(e.phc), phc_before,
           phc_after, wall_ns);
    switch (restore) {
    case TAS_ACT_RESTORE_COMPLETE:
        verdict("PASS", "RESTORE", index, id->device_id,
                "restoration set (DES 12.5, BASET_L/H included) as in the pre-state query, TSN mode off, record clean, TX on the wire (#361)");
        break;
    case TAS_ACT_RESTORE_UNVERIFIED:
        verdict("INCONCLUSIVE_RESTORATION", "RESTORE", index, id->device_id,
                e.operations_pending ? "nothing observed failed, but an operation of this test had not been observed to end before the cycle: the "
                "measured state is not final" :
                "nothing observed failed, but the restoration set (no valid query before and after) or the wire was not measured; see the evidence line");
        break;
    default:
        verdict("CLEANUP_FAILED", "RESTORE", index, id->device_id,
                "restoration incomplete: see the evidence line (cycle, return, driver record or TX on the wire failed)");
        break;
    }
    return restore;
}

/** Frames sent after the activation returned, with PHC times on the line through the two anchors */
static unsigned collect_frames(unsigned first, unsigned end, const TAS_ACT_ANCHOR *a, const TAS_ACT_ANCHOR *b, TAS_ACT_FRAME *out)
{
    unsigned seq, n = 0;

    for (seq = first; seq < end && seq < WIRE_MAX_FRAMES; seq++) {
        TAS_ACT_FRAME *f = &out[n];
        if (!tas_act_phc_at(a, b, g_send_us[seq], &f->sent_ns)) {
            return 0;
        }
        f->seen = g_wire_seen[seq] != 0 && tas_act_phc_at(a, b, g_wire_rx_us[seq], &f->arrival_ns);
        n++;
    }
    return n;
}

/** OBSERVER (#369 amendment, #463): every other enumerated adapter is tried, without a count limit, as the passive capture until
 *  one receives the baseline frames the adapter under test sends. TRUE with that capture still running (g_capture_luid, *nonce) */
static BOOL find_observer(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, SOCKET sock, IN_ADDR ipv4, unsigned *nonce,
                          unsigned *sent, unsigned *failed, unsigned *seen)
{
    UINT32 o, tries = 0;
    unsigned delayed = 0;
    char reason[220];

    g_capture_luid = 0;
    for (o = 0; o < g_nall; o++) {
        int observers;
        if (g_all[o].net_luid == id->net_luid) {
            continue;
        }
        tries++;
        /* No capture is active here (none before the first candidate, wire_stop after each one), so every tag slot is free: each
         * candidate's baseline starts at slot 0 and the number of candidates never exhausts WIRE_MAX_FRAMES (PR #481) */
        g_next_seq = 0;
        *nonce = GetTickCount() ^ GetCurrentProcessId() ^ (o << 24);
        observers = wire_start(id->net_luid, g_all[o].net_luid, id->mac, *nonce, ipv4);
        if (observers != 0) {
            *sent = 0;
            *failed = 0;
            *seen = send_window(sock, *nonce, BASELINE_MS, sent, failed, &delayed);
            printf("    [EVIDENCE] OBSERVER candidate adapter:%u did=0x%04X: capture started, baseline sent=%u sendFailed=%u seen=%u\n",
                   g_all[o].index, g_all[o].device_id, *sent, *failed, *seen);
            if (*sent != 0 && (unsigned long long)*seen * 100 >= (unsigned long long)*sent * TAS_ACT_SEEN_MIN_PERCENT) {
                g_capture_luid = g_all[o].net_luid;
                sprintf_s(reason, sizeof(reason), "adapter:%u did=0x%04X received %u of %u baseline frames the adapter under test sent",
                          g_all[o].index, g_all[o].device_id, *seen, *sent);
                verdict("PASS", "OBSERVER", index, id->device_id, reason);
                return TRUE;
            }
        } else {
            printf("    [EVIDENCE] OBSERVER candidate adapter:%u did=0x%04X: capture not started\n", g_all[o].index, g_all[o].device_id);
        }
        wire_stop();   /* also after 0 observers: the ICMP worker may run */
    }
    sprintf_s(reason, sizeof(reason), "no other enumerated adapter received the baseline frames (%u candidate(s) tried, each listed above): "
              "WIRE and the cleanup's TX probe are not measured; the other checks still run", tries);
    verdict("BLOCKED", "OBSERVER", index, id->device_id, reason);
    return FALSE;
}

/* ---- --hold on the versioned request (#369 amendment, #365 13.1-13.4) ---- */
static avb_u64 next_op_id(void)
{
    if (g_op_id == 0) {
        g_op_id = ((avb_u64)GetCurrentProcessId() << 32) | (avb_u64)GetTickCount();
    }
    if (++g_op_id == 0) {
        g_op_id = 1;
    }
    return g_op_id;
}

/** One HOLD AVB_TAS_OP_REQUEST: the verified schedule set, the bound adapter, the metadata as the test's own query reports it */
static void build_op(AVB_TAS_OP_REQUEST *r, avb_u64 luid, const AVB_TAS_QUERY_HW_REQUEST *q, long long base, avb_u32 frame)
{
    unsigned i;

    ZeroMemory(r, sizeof(*r));
    r->version = AVB_TAS_OP_VERSION;
    r->size = (avb_u32)sizeof(*r);
    r->net_luid = luid;
    r->client_op_id = next_op_id();
    r->expected_generation = q->generation;
    r->context_epoch = q->context_epoch;
    r->pre_activation = AVB_TAS_PRE_HOLD;
    r->schedule.base_time_ns = (avb_u64)base;
    r->schedule.cycle_ns = (avb_u32)CYCLE_NS;
    for (i = 0; i < AVB_TAS_QUEUES; i++) {
        r->schedule.queue[i].start_ns = (avb_u32)WINDOW_START_NS;
        r->schedule.queue[i].end_ns = (avb_u32)WINDOW_END_NS;
        r->schedule.queue[i].max_frame_bytes = frame;
    }
}

typedef struct {
    HANDLE h, go;
    AVB_TAS_OP_REQUEST sent, r;
    LONG status;
    DWORD got;
} OP_CALL;

static DWORD WINAPI op_thread(LPVOID arg)
{
    OP_CALL *c = (OP_CALL *)arg;
    (void)WaitForSingleObject(c->go, INFINITE);
    c->status = avb_ioctl_ntstatus(c->h, IOCTL_AVB_TAS_ACTIVATE_80C, &c->r, sizeof(c->r), &c->r, sizeof(c->r), &c->got);
    return 0;
}

static void print_op(const char *label, const OP_CALL *c)
{
    char status_text[96];

    tas_fv_status_text(c->status != AVB_NTSTATUS_UNAVAILABLE, c->status, status_text, sizeof(status_text));
    printf("    %s: op=0x%016llX %s information=%lu%s out_flags=0x%X reserved1=0x%X\n", label, c->sent.client_op_id,
           status_text, c->got, c->status == 0 && c->got == sizeof(c->r) &&
           memcmp(&c->r, &c->sent, offsetof(AVB_TAS_OP_REQUEST, out_flags)) != 0 ? " (inputs NOT echoed)" : "", c->r.out_flags,
           c->r.reserved1);
}

/** ACCESS on the versioned code: a read-only handle (FILE_WRITE_ACCESS, #362, #365 13.3). The request is invalid (version 0), so
 *  nothing is written even if the access check were missing */
static void check_access_80c(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    AVB_TAS_OP_REQUEST r;
    AVB_TAS_STATE s;
    DWORD got = 0;
    LONG st;
    BOOL state_ok;
    char reason[200];
    HANDLE h = open_bound(GENERIC_READ, id->net_luid);

    if (h == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", "ACCESS", index, id->device_id, "cannot open and bind a read-only handle");
        return;
    }
    ZeroMemory(&r, sizeof(r));
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &r, sizeof(r), &r, sizeof(r), &got);
    state_ok = read_state(h, &s);
    CloseHandle(h);
    printf("    read-only handle: IOCTL_AVB_TAS_ACTIVATE_80C ntstatus=0x%08lX information=%lu; GET_TAS_STATE ok=%d\n", (unsigned long)st,
           got, state_ok);
    if (st == (LONG)STATUS_ACCESS_DENIED && got == 0 && state_ok) {
        verdict("PASS", "ACCESS", index, id->device_id, "STATUS_ACCESS_DENIED with no output; GET_TAS_STATE still served");
    } else {
        sprintf_s(reason, sizeof(reason), "expected STATUS_ACCESS_DENIED with no output and GET_TAS_STATE served; ntstatus=0x%08lX "
                  "information=%lu, GET_TAS_STATE %s", (unsigned long)st, got, state_ok ? "served" : "not served");
        verdict("FAIL", "ACCESS", index, id->device_id, reason);
    }
}

/** A query carrying a lookup id (#365 12.1): LOOKUP evidence */
static void query_lookup(HANDLE h, avb_u64 op, QUERY_READ *r)
{
    ZeroMemory(r, sizeof(*r));
    r->q.version = AVB_TAS_QUERY_VERSION;
    r->q.size = (avb_u32)sizeof(r->q);
    r->q.lookup_client_op_id = op;
    r->status = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_QUERY_HW, &r->q, sizeof(r->q), &r->q, sizeof(r->q), &r->got);
}

/** Pre-state proved by the test's own reads (#369): GET_TAS_STATE CLEAN and a clean, readable TAS query. Prints both.
 *  *armed: the record's armed value, or -1 when GET_TAS_STATE could not be read */
static BOOL prove_prestate(HANDLE h, const char *label, QUERY_READ *q, LONG *armed)
{
    AVB_TAS_STATE s;
    BOOL record = read_state(h, &s);

    *armed = record ? (LONG)s.armed : -1;
    if (record) {
        print_state(label, &s);
    } else {
        printf("    GET_TAS_STATE %s: unreadable\n", label);
    }
    query(h, q);
    print_query(label, q);
    return record && s.armed == AVB_TAS_STATE_CLEAN && query_clean(q);
}

/**
 * Test-owned setup recovery (#369 pre-state, #365 13.7 "tests own setup"): a pre-state not proved clean is recovered once through
 * this test's own NIC cycle, the recovery its cleanup uses, then the link is waited for and the pre-state proved again. Closes h.
 * Returns a bound handle with a proved pre-state, or INVALID_HANDLE_VALUE with the reason in why. Nothing else is attempted.
 */
static HANDLE recover_prestate(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, DEVINST inst, QUERY_READ *q,
                               const char **why)
{
    MIB_IF_ROW2 row;
    DWORD start;
    BOOL cycled;
    LONG armed;

    printf("\n  --- Setup: pre-state not proved clean, recovered through this test's own NIC cycle ---\n");
    /* From here the test owns a state change: an abort reports it (report_abort) until it is verified or reported below */
    g_pending_did = id->device_id;
    InterlockedExchange(&g_pending_setup, 1);
    InterlockedExchange(&g_pending_adapter, (LONG)index);
    CloseHandle(h);   /* an open bound handle must not hold the adapter context across the detach */
    cycled = cm_bounded(inst, FALSE, DISABLE_BOUND_MS);
    if (cycled) {
        Sleep(TAS_CYCLE_PAUSE_MS);
        cycled = cm_bounded(inst, TRUE, ENABLE_BOUND_MS);
    } else {
        printf("    enable not attempted: the disable did not complete and may still be pending in Windows\n");
    }
    h = cycled ? wait_for_adapter(id) : INVALID_HANDLE_VALUE;
    if (h == INVALID_HANDLE_VALUE) {
        verdict("CLEANUP_FAILED", "SETUP", index, id->device_id,
                "the setup recovery's NIC cycle did not complete or the adapter did not return; a timed-out disable may still be "
                "pending in Windows. Operator: NIC cycle once it ends, then TC-TSNREG-001");
        /* Tracking ends only once the failure is recorded: an abort before this line still reports the setup phase */
        InterlockedExchange(&g_pending_adapter, -1);
        InterlockedExchange(&g_pending_setup, 0);
        *why = "the setup recovery's NIC cycle did not complete or the adapter did not return";
        return INVALID_HANDLE_VALUE;
    }
    start = GetTickCount();
    while (GetTickCount() - start < RETURN_BOUND_MS) {
        if (read_if(id->net_luid, &row) && row.OperStatus == IfOperStatusUp) {
            break;
        }
        Sleep(TAS_CYCLE_RETRY_MS);
    }
    Sleep(SETTLE_MS);
    if (!prove_prestate(h, "after the setup recovery", q, &armed)) {
        /* The test cycled the NIC and did not establish a clean state: observed residue is a cleanup failure of its setup,
         * an unmeasurable state is inconclusive. Either way the activation stays BLOCKED (the caller) */
        BOOL residue = (armed >= 0 && armed != AVB_TAS_STATE_CLEAN) || (query_readable(q) && !query_clean(q));
        if (residue) {
            verdict("CLEANUP_FAILED", "SETUP", index, id->device_id,
                    "after the setup recovery NIC cycle the driver record is not CLEAN or the readable TAS query is not clean (TSN mode, "
                    "slots or restoration); see the observations above. Operator: NIC cycle, then TC-TSNREG-001");
        } else {
            verdict("INCONCLUSIVE_RESTORATION", "SETUP", index, id->device_id,
                    "after the setup recovery NIC cycle the state could not be measured (GET_TAS_STATE unreadable or the TAS query not "
                    "readable); see the observations above");
        }
        InterlockedExchange(&g_pending_adapter, -1);   /* only after the outcome is recorded */
        InterlockedExchange(&g_pending_setup, 0);
        *why = "the pre-state is still not proved clean after the test-owned setup recovery (GET_TAS_STATE CLEAN and a clean, "
               "readable TAS query); see both observations above";
        CloseHandle(h);
        return INVALID_HANDLE_VALUE;
    }
    printf("    setup recovery: pre-state proved clean after the NIC cycle\n");
    InterlockedExchange(&g_pending_adapter, -1);   /* only after the final state is verified */
    InterlockedExchange(&g_pending_setup, 0);
    return h;
}

/** --metadata-events: one generation measurement across an event (#352 R1). PASS when both replies are valid, report a
 *  non-zero pair in the same context and the generation moved by exactly `expected`; FAIL on any other measured move (a
 *  decrease included); INCONCLUSIVE when a reply is not valid, reports 0 (not reported, never a value) or names another
 *  context (epoch changed). Every value is printed */
static void meta_line(const char *check, UINT32 index, avb_u16 did, const QUERY_READ *a, const QUERY_READ *b, avb_u64 expected,
                      const char *what)
{
    char reason[420];

    if (!query_valid(a) || !query_valid(b) || a->q.generation == 0 || a->q.context_epoch == 0 || b->q.generation == 0 ||
        b->q.context_epoch == 0) {
        sprintf_s(reason, sizeof(reason), "%s: not measured: before valid %d gen %llu epoch %llu, after valid %d gen %llu epoch %llu "
                  "(0 = not reported, never a value)", what, query_valid(a), a->q.generation, a->q.context_epoch, query_valid(b),
                  b->q.generation, b->q.context_epoch);
        verdict("INCONCLUSIVE", check, index, did, reason);
    } else if (b->q.context_epoch != a->q.context_epoch) {
        sprintf_s(reason, sizeof(reason), "%s: the epoch changed (%llu -> %llu): another context, the generations are not comparable",
                  what, a->q.context_epoch, b->q.context_epoch);
        verdict("INCONCLUSIVE", check, index, did, reason);
    } else if (b->q.generation >= a->q.generation && b->q.generation - a->q.generation == expected) {
        sprintf_s(reason, sizeof(reason), "%s: generation %llu -> %llu in context %llu (+%llu as required)", what, a->q.generation,
                  b->q.generation, a->q.context_epoch, expected);
        verdict("PASS", check, index, did, reason);
    } else {
        sprintf_s(reason, sizeof(reason), "%s: generation %llu -> %llu in context %llu, required +%llu", what, a->q.generation,
                  b->q.generation, a->q.context_epoch, expected);
        verdict("FAIL", check, index, did, reason);
    }
}

/* ---- --hold STATUS_* (#369 for #350): the schedule status, the retained commit and the read-only property of the query ---- */
#define STATUS_POLL_MS 100u
/* K8 for #365 12.4: FALSE until #472 EVENT is accepted as verified evidence. A published fact, never derived from a run of this test */
#define TAS_STATUS_K8_VERIFIED FALSE

static void print_status(const char *label, const QUERY_READ *r)
{
    char text[64];

    sprintf_s(text, sizeof(text), "status %s", label);
    print_query(text, r);
    if (query_valid(r)) {
        printf("    status %s: current_commit state=%u bracket=[%llu, %llu] record base=%llu cycle=%u q0=[%u, %u] frame=%u; next_commit state=%u\n",
               label, r->q.current_commit.state, r->q.current_commit.phc_before_commit_ns, r->q.current_commit.phc_after_commit_ns,
               r->q.current.base_time_ns, r->q.current.cycle_ns, r->q.current.queue[0].start_ns, r->q.current.queue[0].end_ns,
               r->q.current.queue[0].max_frame_bytes, r->q.next_commit.state);
    }
}

static void status_verdict(const char *check, TAS_STATUS_CLASS c, UINT32 index, avb_u16 did, const char *expected, const char *observed)
{
    char reason[900];

    sprintf_s(reason, sizeof(reason), "%s; expected %s; observed %s", tas_status_class_name(c), expected, observed);
    verdict(tas_status_tag(c), check, index, did, reason);
}

static long long wall_now_ns(void)
{
    LARGE_INTEGER now, freq;

    QueryPerformanceCounter(&now);
    QueryPerformanceFrequency(&freq);
    return (long long)((double)now.QuadPart * 1e9 / (double)freq.QuadPart);
}

/** --metadata-events STATUS_*: the schedule status after one PHC reseed under the schedule that op committed. event: the caller observed the
 *  reseed's completion and its effect on the PHC */
static void meta_reseed_status(const char *check, UINT32 index, avb_u16 did, const QUERY_READ *before, const QUERY_READ *after,
                               const AVB_TAS_OP_REQUEST *op, BOOL event, const char *what)
{
    const AVB_TAS_QUERY_HW_REQUEST *b = &before->q, *a = &after->q;
    char seen[400];

    printf("    [EVIDENCE] %s: %s: event %s; this commit is epoch %llu generation %llu (request + 1) BaseT %llu\n", check, what,
           event ? "observed" : "NOT observed", op->context_epoch, op->expected_generation + 1, op->schedule.base_time_ns);
    printf("    [EVIDENCE] %s: before: valid %d epoch %llu generation %llu commit state=%u bracket=[%llu, %llu] base=%llu cycle=%u\n", check,
           query_valid(before), b->context_epoch, b->generation, b->current_commit.state, b->current_commit.phc_before_commit_ns,
           b->current_commit.phc_after_commit_ns, b->current.base_time_ns, b->current.cycle_ns);
    printf("    [EVIDENCE] %s: after: valid %d epoch %llu generation %llu commit state=%u bracket=[%llu, %llu] base=%llu cycle=%u next_commit=%u\n",
           check, query_valid(after), a->context_epoch, a->generation, a->current_commit.state, a->current_commit.phc_before_commit_ns,
           a->current_commit.phc_after_commit_ns, a->current.base_time_ns, a->current.cycle_ns, a->next_commit.state);
    sprintf_s(seen, sizeof(seen), "current %u/0x%X next %u/0x%X commit %u snapshot 0x%X generation %llu PHC [%llu, %llu]; before the event current "
              "%u/0x%X next %u/0x%X commit %u generation %llu", a->current_status, a->current_reasons, a->next_status, a->next_reasons,
              a->current_commit.state, a->snapshot_reasons, a->generation, a->phc_before_ns, a->phc_after_ns, b->current_status,
              b->current_reasons, b->next_status, b->next_reasons, b->current_commit.state, b->generation);
    status_verdict(check, tas_status_reseed(query_valid(before), b, query_valid(after), a, op, event), index, did,
                   "INCONSISTENT (6) with PHC_RESET_SINCE_COMMIT (0x80), commit PHC_DISCONTINUOUS (3) with the committed schedule, next NONE (1)", seen);
}

/** Every line is its own measurement. op: the committed request, whose pair identifies the commit. race / commit / pending: the queries
 *  immediately before the race, right after it and after the refused requests. stats0 / row0: the adapter's statistics and link before the activation */
static void check_status(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, BOOL committed, const AVB_TAS_OP_REQUEST *op,
                         const QUERY_READ *race, const QUERY_READ *commit, const QUERY_READ *pending,
                         const AVB_DRIVER_STATISTICS *stats0, const MIB_IF_ROW2 *row0)
{
    const AVB_TAS_SCHEDULE *sent = &op->schedule;
    static const char *const checks[] = { "STATUS_RECORD", "STATUS_PENDING", "STATUS_ACTIVE", "STATUS_NEXT", "STATUS_READONLY" };
    AVB_DRIVER_STATISTICS sa, sb, sc;
    QUERY_READ past, again;
    TAS_STATUS_CONTROL cp, ca;
    TAS_STATUS_CLASS first, second;
    MIB_IF_ROW2 row1;
    BOOL read_a, read_b, read_c, row_ok, link_same, none_counted, own_only, outer;
    avb_u64 lo = 0, hi = 0;
    DWORD start;
    unsigned k;
    char seen[500];

    if (!committed) {
        for (k = 0; k < sizeof(checks) / sizeof(checks[0]); k++) {
            verdict("BLOCKED", checks[k], index, id->device_id, "no committed schedule (see COMMIT)");
        }
        return;
    }
    printf("\n  --- Schedule status past BaseT ---\n");
    start = GetTickCount();
    for (;;) {   /* the time bound only ends the wait: whether BaseT has passed is measured in the query's own PHC bracket */
        query(h, &past);
        if ((tas_status_observable(query_valid(&past), &past.q) && past.q.phc_before_ns >= sent->base_time_ns) ||
            GetTickCount() - start >= SEND_BOUND_MS) {
            break;
        }
        Sleep(STATUS_POLL_MS);
    }
    read_a = read_stats(h, &sa);
    read_b = read_stats(h, &sb);
    query(h, &past);
    query(h, &again);
    read_c = read_stats(h, &sc);
    row_ok = read_if(id->net_luid, &row1);
    print_status("past BaseT", &past);
    print_status("past BaseT, again", &again);

    link_same = row_ok && row0->MediaConnectState == MediaConnectStateConnected && row1.MediaConnectState == MediaConnectStateConnected &&
                row0->TransmitLinkSpeed == row1.TransmitLinkSpeed && query_valid(race) && query_valid(&past) &&
                race->q.link_speed_mbps != 0 && race->q.link_speed_mbps == past.q.link_speed_mbps;
    none_counted = tas_status_no_event_counted(TRUE, stats0, read_c, &sc, link_same);
    own_only = read_a && read_b && read_c && sb.IoctlCount == sa.IoctlCount + 1 && sc.IoctlCount == sb.IoctlCount + 3 &&
               sb.FilterPauseCount == sc.FilterPauseCount && sb.FilterRestartCount == sc.FilterRestartCount;
    printf("    [EVIDENCE] events since before the activation: statistics %s, status+%lld pnp+%lld pause+%lld restart+%lld attach+%lld "
           "detach+%lld; OS link %s state %d -> %d, %llu -> %llu bit/s; driver link speed %u -> %u Mbit/s: %s (this observation only: no "
           "proof of complete event capture and none of #472 EVENT)\n",
           read_c ? "read" : "NOT read", read_c ? (long long)(sc.FilterStatusCount - stats0->FilterStatusCount) : 0LL,
           read_c ? (long long)(sc.FilterNetPnPCount - stats0->FilterNetPnPCount) : 0LL,
           read_c ? (long long)(sc.FilterPauseCount - stats0->FilterPauseCount) : 0LL,
           read_c ? (long long)(sc.FilterRestartCount - stats0->FilterRestartCount) : 0LL,
           read_c ? (long long)(sc.FilterAttachCount - stats0->FilterAttachCount) : 0LL,
           read_c ? (long long)(sc.FilterDetachCount - stats0->FilterDetachCount) : 0LL, row_ok ? "read" : "NOT read",
           (int)row0->MediaConnectState, row_ok ? (int)row1.MediaConnectState : -1, row0->TransmitLinkSpeed, row_ok ? row1.TransmitLinkSpeed : 0ULL,
           query_valid(race) ? race->q.link_speed_mbps : 0u, query_valid(&past) ? past.q.link_speed_mbps : 0u,
           none_counted ? "no event was counted" : "an event was counted, or the counters or the link were not measured");
    tas_status_control(query_valid(commit), &commit->q, query_valid(pending), &pending->q, op, none_counted,
                       TAS_STATUS_K8_VERIFIED, &cp);
    tas_status_control(query_valid(commit), &commit->q, query_valid(&past), &past.q, op, none_counted,
                       TAS_STATUS_K8_VERIFIED, &ca);
    printf("    [EVIDENCE] control of this commit: before BaseT %s contradiction=0x%X, past BaseT %s contradiction=0x%X "
           "(0x1 mode off, 0x2 windows or cycle differ from the committed schedule, 0x4 PHC below, 0x8 context, 0x10 generation); this commit is epoch %llu "
           "generation %llu (request + 1), identified before BaseT %d, past it %d\n", cp.measured ? "measured" : "NOT measured",
           cp.contradiction, ca.measured ? "measured" : "NOT measured", ca.contradiction, op->context_epoch, op->expected_generation + 1,
           cp.identified, ca.identified);
    printf("    [EVIDENCE] registers against the committed schedule: before BaseT %s mismatch=0x%X, past BaseT %s mismatch=0x%X (slot reason bits)\n",
           cp.compared ? "compared" : "NOT compared", cp.mismatch, ca.compared ? "compared" : "NOT compared", ca.mismatch);

    outer = tas_status_observable(query_valid(race), &race->q) && tas_status_observable(query_valid(commit), &commit->q);
    if (outer) {
        lo = race->q.phc_after_ns;
        hi = commit->q.phc_before_ns;
    }
    first = tas_status_record(query_valid(pending), &pending->q, sent, outer, lo, hi, &cp);
    second = tas_status_record(query_valid(&past), &past.q, sent, outer, lo, hi, &ca);
    sprintf_s(seen, sizeof(seen), "before BaseT state %u bracket [%llu, %llu] base %llu (%s), past BaseT state %u bracket [%llu, %llu] base %llu "
              "(%s); test readings %s [%llu, %llu]", pending->q.current_commit.state, pending->q.current_commit.phc_before_commit_ns,
              pending->q.current_commit.phc_after_commit_ns, pending->q.current.base_time_ns, tas_status_is_fail(first) ? "FAIL" :
              (first == TAS_STATUS_PASS ? "PASS" : "not judged"), past.q.current_commit.state, past.q.current_commit.phc_before_commit_ns,
              past.q.current_commit.phc_after_commit_ns, past.q.current.base_time_ns, tas_status_is_fail(second) ? "FAIL" :
              (second == TAS_STATUS_PASS ? "PASS" : "not judged"), outer ? "measured" : "NOT measured", lo, hi);
    status_verdict("STATUS_RECORD", tas_status_worst(first, second), index, id->device_id,
                   "RETAINED (2) with the requested schedule and a bracket before BaseT inside the test's readings, in both queries", seen);

    first = tas_status_slot(AVB_TAS_ST_PENDING, query_valid(pending), &pending->q, &cp);
    sprintf_s(seen, sizeof(seen), "current %u/0x%X snapshot 0x%X, PHC [%llu, %llu], BaseT %llu", pending->q.current_status,
              pending->q.current_reasons, pending->q.snapshot_reasons, pending->q.phc_before_ns, pending->q.phc_after_ns, sent->base_time_ns);
    status_verdict("STATUS_PENDING", first, index, id->device_id, "PENDING (3) without reasons before BaseT", seen);

    second = tas_status_slot(AVB_TAS_ST_INFERRED_ACTIVE, query_valid(&past), &past.q, &ca);
    sprintf_s(seen, sizeof(seen), "current %u/0x%X snapshot 0x%X, PHC [%llu, %llu], BaseT %llu", past.q.current_status,
              past.q.current_reasons, past.q.snapshot_reasons, past.q.phc_before_ns, past.q.phc_after_ns, sent->base_time_ns);
    status_verdict("STATUS_ACTIVE", second, index, id->device_id,
                   "INFERRED_ACTIVE (4) without reasons past BaseT for the full #369 requirement (an inference, never HARDWARE_VERIFIED); while K8 is "
                   "not verified #365 12.4 keeps it UNKNOWN (7) with LINK_EVENTS_UNOBSERVED (0x800), nonpassing here", seen);

    first = tas_status_next(query_valid(pending), &pending->q, &cp);
    second = tas_status_next(query_valid(&past), &past.q, &ca);
    sprintf_s(seen, sizeof(seen), "before BaseT next %u/0x%X commit %u, past BaseT next %u/0x%X commit %u", pending->q.next_status,
              pending->q.next_reasons, pending->q.next_commit.state, past.q.next_status, past.q.next_reasons, past.q.next_commit.state);
    status_verdict("STATUS_NEXT", tas_status_worst(first, second), index, id->device_id,
                   "next NONE (1) without reasons, no CYCLE_MISMATCH, next_commit NONE (1), in both queries", seen);

    first = tas_status_readonly(query_valid(&past) && query_valid(&again), &past.q, &again.q, own_only);
    second = tas_status_readonly(query_valid(pending) && query_valid(&past), &pending->q, &past.q, FALSE);
    sprintf_s(seen, sizeof(seen), "generation %llu before BaseT, %llu and %llu in two successive queries past it, epoch %llu, %llu, %llu; between "
              "the two successive queries %s", pending->q.generation, past.q.generation, again.q.generation, pending->q.context_epoch,
              past.q.context_epoch, again.q.context_epoch, own_only ? "only this test's own IOCTLs were counted" :
              "other IOCTLs are not excluded");
    status_verdict("STATUS_READONLY", tas_status_worst(first, second), index, id->device_id, "generation and epoch unchanged by queries", seen);
}

static void run_meta_race(HANDLE h, HANDLE ha, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame, BOOL back);
static avb_u64 run_meta_restart(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame);
static void meta_new_context(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u64 old_epoch);
static void run_meta_mismatch(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame);
static void run_failret(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qbefore,
                        long long base, avb_u32 frame);
static void run_succret(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qbefore,
                        long long base, avb_u32 frame);
#ifndef NDEBUG
static void run_meta_link(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame);
#endif

static void run_adapter(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    static TAS_ACT_FRAME frames[WIRE_MAX_FRAMES];
    AVB_DRIVER_STATISTICS stats;
    AVB_TAS_STATE s;
    AVB_TAS_ACTIVATE_REQUEST req;
    AVB_TAS_OP_REQUEST req_op;
    BOOL committed = FALSE;
    TAS_ACT_ANCHOR before_anchor, after_anchor;
    QUERY_READ qbefore;
    TAS_ACT_WIRE_COUNTS wc = {0};
    TAS_ACT_WIRE_CLASS wclass = TAS_ACT_WIRE_UNOBSERVED;
    TAS_ACT_RESTORE_CLASS restore;
    LONG armed_before;
    unsigned raw_sent = 0, raw_seen = 0;   /* after the activation: frames sendto accepted, and of those the unique ones the
                                              capture saw; read before cleanup reuses the capture */
    unsigned raw_send_failed = 0;          /* after the activation: sendto failures (observed, not counted as sent) */
    BOOL mapped = FALSE;                   /* every such frame got a PHC time: the timing counts mean something */
    BOOL anchor_ok = FALSE;                /* the PHC anchor after the frames drained was read */
    MIB_IF_ROW2 row;
    LARGE_INTEGER qpc;
    IN_ADDR ipv4;
    SOCKET sock;
    HANDLE h, h2;
    BOOL other_link = FALSE;
    long long phc = 0, base;
    unsigned nonce, sent = 0, send_failed = 0, seen = 0, first_after = 0;
    avb_u32 mbps, frame;
    DEVINST inst;
    LONG captured = 0, from_target = 0;
    QUERY_READ st_race, st_commit, st_pending;   /* --hold STATUS_*: immediately before the race, right after it, before BaseT */

    BOOL wire = FALSE, has_link, has_ip = FALSE;
    char why[300];

    printf("\n=== adapter:%u did=0x%04X luid=0x%016llX ifIndex=%u ===\n", index, id->device_id, id->net_luid, id->if_index);
    g_ran++;
    g_next_seq = 0;   /* per adapter run: no capture is active here, so every tag slot is free */
    g_capture_luid = 0;   /* no observer carried over from the previous adapter run; find_observer sets it only when one is found (PR #481) */
    ZeroMemory(&ipv4, sizeof(ipv4));
    if (!owned_ops_settled(&g_ops, id->net_luid, 0) || m5_pending(id->net_luid)) {
        verdict("BLOCKED", "COMMIT", index, id->device_id,
                "an operation of an earlier case of this process on this adapter has not been observed to end: no pre-state can be established");
        return;
    }
    if (!find_devinst(id->net_luid, &inst)) {
        verdict("BLOCKED", "COMMIT", index, id->device_id,
                "cannot resolve the adapter device node required for NIC-cycle cleanup");
        return;
    }

    /* Up to the activation: reads, bounded TX and, only when the pre-state is not proved clean, the test-owned setup recovery */
    h = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    if (h == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", "COMMIT", index, id->device_id, "cannot bind a handle to the adapter");
        return;
    }
    /* Pre-state proved by the TAS query, as #369 requires; also the restoration reference. Not proved: recovered, not vetoed */
    if (!prove_prestate(h, "before", &qbefore, &armed_before)) {
        const char *why = NULL;
        h = recover_prestate(h, index, id, inst, &qbefore, &why);
        if (h == INVALID_HANDLE_VALUE) {
            verdict("BLOCKED", "COMMIT", index, id->device_id, why);
            return;
        }
    }
    /* The link and an IPv4 address serve the wire and the cleanup's TX probe only: without them those are unmeasured, the
     * activation still runs (#369 amendment, #463). The MTU sizes max_frame_bytes */
    if (!read_if(id->net_luid, &row)) {
        verdict("BLOCKED", "COMMIT", index, id->device_id, "GetIfEntry2 failed: no MTU for max_frame_bytes");
        CloseHandle(h);
        return;
    }
    has_link = row.OperStatus == IfOperStatusUp;
    has_ip = has_link && find_addressing(id->net_luid, &ipv4, &other_link);
    g_cleanup_link_was_up = has_link;
    printf("    [EVIDENCE] another adapter up with a gateway: %s (diagnostic only, not a precondition: the owned NIC cycle may interrupt the host network; evidence is kept locally, #463)\n", other_link ? "yes" : "no");
    mbps = has_link ? (avb_u32)(row.TransmitLinkSpeed / 1000000ULL) : 0u;
    frame = (avb_u32)row.Mtu + FRAME_OVERHEAD_BYTES;
    printf("    link=%s %u Mbit/s ipv4=%s mtu=%lu frameOnWire=%u\n", has_link ? "up" : "down", mbps, has_ip ? "yes" : "no", row.Mtu, frame);
    if (g_mode == MODE_HOLD || g_mode == MODE_PASS) {   /* #370 amendment: --pass no longer calls function 71 */
        check_access_80c(index, id);
    }
    sock = has_ip ? open_tx_socket(ipv4) : INVALID_SOCKET;
    nonce = 0;
    if (sock != INVALID_SOCKET) {
        wire = find_observer(index, id, sock, ipv4, &nonce, &sent, &send_failed, &seen);
    } else {
        verdict("BLOCKED", "OBSERVER", index, id->device_id, has_ip ? "no TX socket: WIRE and the cleanup's TX probe are not measured; "
                "the other checks still run" : "no link or no IPv4 address: no frames can be sent, WIRE and the cleanup's TX probe are not "
                "measured; the other checks still run");
    }
    if (!wire && sock != INVALID_SOCKET) {
        closesocket(sock);
        sock = INVALID_SOCKET;
    }
    printf("    baseline: sent=%u sendFailed=%u seen=%u (observer %s)\n", sent, send_failed, seen, wire ? "established" : "none");
    h2 = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    if (h2 == INVALID_HANDLE_VALUE || !read_stats(h, &stats) || !take_anchor(h, &before_anchor, "before") || !read_phc(h, &phc)) {
        if (h2 != INVALID_HANDLE_VALUE) { CloseHandle(h2); }
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        verdict("BLOCKED", "COMMIT", index, id->device_id, "second handle, statistics or PHC unavailable before the activation");
        CloseHandle(h);
        return;
    }
    QueryPerformanceCounter(&qpc);
    {   /* BaseT lead: BASE_LEAD_NS, or the queried limits.min_margin_ns plus headroom when established and larger (#369 amendment) */
        long long lead = BASE_LEAD_NS;
        if (qbefore.q.limits.min_margin_state == AVB_TAS_LIMIT_ESTABLISHED) {
            if (qbefore.q.limits.min_margin_ns > (avb_u64)(LEAD_MAX_NS - LEAD_HEADROOM_NS)) {
                sprintf_s(why, sizeof(why), "limits.min_margin_ns %llu needs a lead beyond the test's bound of %lld ns",
                          qbefore.q.limits.min_margin_ns, (long long)LEAD_MAX_NS);
                CloseHandle(h2);
                if (wire) { wire_stop(); }
                if (sock != INVALID_SOCKET) { closesocket(sock); }
                verdict("BLOCKED", "COMMIT", index, id->device_id, why);
                CloseHandle(h);
                return;
            }
            if ((long long)qbefore.q.limits.min_margin_ns + LEAD_HEADROOM_NS > lead) {
                lead = (long long)qbefore.q.limits.min_margin_ns + LEAD_HEADROOM_NS;
            }
        }
        printf("    [EVIDENCE] BaseT lead %lld ns (limits.min_margin_ns %llu, state %u: %s)\n", lead, qbefore.q.limits.min_margin_ns,
               qbefore.q.limits.min_margin_state, qbefore.q.limits.min_margin_state == AVB_TAS_LIMIT_ESTABLISHED ? "established" :
               "not established, D.3: the test's own 1.5 s lead");
        base = (phc + lead + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS;
    }
    build_request(&req, g_mode == MODE_PASS ? AVB_TAS_PRE_PASS : AVB_TAS_PRE_HOLD, base, mbps, frame);
    ZeroMemory(&req_op, sizeof(req_op));
    if (g_mode == MODE_FAULT) {
        printf("    request: pre=%u base=%lld (PHC %lld, lead %lld ms) cycle=%u window=%lld..%lld ms link=%u frame=%u\n", req.pre_activation, base,
               phc, (base - phc) / NS_PER_MS, req.cycle_ns, WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS, mbps, frame);
    }

    /* First mutation. From here the cleanup always runs, whatever TAS_ACTIVATE returns */
    g_pending_did = id->device_id;
    InterlockedExchange(&g_pending_adapter, (LONG)index);

    if (g_mode == MODE_META && g_meta_case == 4) {
        /* TC-TASACT-META-004: FilterRestart with a retained schedule. h controls and measures, h2 is the second instance (closed there) */
        avb_u64 old_epoch;

        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        old_epoch = run_meta_restart(h, h2, index, id, frame);
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        meta_new_context(index, id, old_epoch);
        return;
    }

    if (g_mode == MODE_META && g_meta_case == 7) {
        /* TC-TASACT-META-007: h queries and judges; the MDIO restart has its own read/write handle bound to the same NET_LUID */
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        CloseHandle(h2);
#ifndef NDEBUG
        run_meta_link(h, index, id, frame);
#else
        verdict("INCONCLUSIVE", "COMMIT", index, id->device_id, "built with NDEBUG: META-007 is not compiled (never PASS)");
        m5_not_run("INCONCLUSIVE", index, id->device_id, "built with NDEBUG: not exercised");
#endif
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_META && (g_meta_case == 5 || g_meta_case == 6)) {
        /* TC-TASACT-META-005 and -006: one handle for every access of the case */
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        CloseHandle(h2);
        run_meta_mismatch(h, index, id, frame);
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_META && g_meta_case != 1) {
        /* TC-TASACT-META-002 and -003: the F1 interleaving. h controls and measures, h2 sends the ACTIVATE (closed by run_meta_race) */
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        run_meta_race(h, h2, index, id, frame, g_meta_case == 3);
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_META) {
        /* --metadata-events (#352 R1 L9/L10, under #357). Each line is its own measurement; a missing one is named, never read as
         * unchanged. The owned cleanup below always runs */
        AVB_TAS_OP_REQUEST op;
        AVB_TIMESTAMP_REQUEST ts;
        AVB_OFFSET_REQUEST off;
        AVB_DISARM_TAS_REQUEST dis;
        AVB_TAS_REQUEST setup;
        QUERY_READ qm0, qm1, qa, qb, qc, qd, qe, qf;
        DWORD information = 0;
        LONG st;
        long long phc2 = 0, base2, w0, w1, w2, w3;
        BOOL retained, stepped;

        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        CloseHandle(h2);

        /* CLEAN_EVENT: a PHC offset step while the record is CLEAN: L10 applies to a retained schedule only, so +0 */
        query(h, &qm0);
        print_query("before the clean-state event", &qm0);
        ZeroMemory(&off, sizeof(off));
        off.offset_ns = META_OFFSET_NS;
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_PHC_OFFSET_ADJUST, &off, sizeof(off), &off, sizeof(off), &information);
        printf("    [EVIDENCE] PHC_OFFSET_ADJUST +%lld ns on the CLEAN record: ntstatus=0x%08lX information=%lu status=0x%X\n",
               (long long)META_OFFSET_NS, (unsigned long)st, information, off.status);
        query(h, &qm1);
        print_query("after the clean-state event", &qm1);
        if (st != 0) {
            sprintf_s(why, sizeof(why), "the PHC offset step did not complete (ntstatus=0x%08lX): no event to judge", (unsigned long)st);
            verdict("INCONCLUSIVE", "CLEAN_EVENT", index, id->device_id, why);
        } else {
            meta_line("CLEAN_EVENT", index, id->device_id, &qm0, &qm1, 0, "PHC offset step with the record CLEAN (no retained schedule)");
        }

        /* COMMIT: the retained schedule the L10 events need (HOLD, explicit acceptance, the pair of the query just taken) */
        retained = FALSE;
        if (!read_phc(h, &phc2)) {
            verdict("BLOCKED", "COMMIT", index, id->device_id, "PHC unavailable: no BaseT can be placed for the retained schedule");
        } else {
            base2 = (phc2 + BASE_LEAD_NS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS;
            build_op(&op, id->net_luid, &qm1.q, base2, frame);
            op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
            information = 0;
            st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE, &op, sizeof(op), &op, sizeof(op), &information);
            printf("    [EVIDENCE] activation: op=0x%016llX base=%lld (PHC %lld) gen=%llu epoch=%llu -> ntstatus=0x%08lX information=%lu "
                   "out_flags=0x%X\n", op.client_op_id, base2, phc2, op.expected_generation, op.context_epoch, (unsigned long)st,
                   information, op.out_flags);
            retained = st == 0 && information == (DWORD)sizeof(op);
            if (retained) {
                verdict("PASS", "COMMIT", index, id->device_id, "COMMITTED: a schedule is retained for the L10 events");
            } else {
                sprintf_s(why, sizeof(why), "the HOLD activation did not commit (ntstatus=0x%08lX information=%lu)", (unsigned long)st,
                          information);
                verdict("FAIL", "COMMIT", index, id->device_id, why);
            }
        }
        w0 = wall_now_ns();
        query(h, &qa);
        w1 = wall_now_ns();
        print_query("after the commit", &qa);

        /* RESEED_SET and ONCE: SET_TIMESTAMP (a PHC reseed) while the schedule is retained invalidates the old view exactly
         * once in that event (L10); repeated queries do not advance it */
        if (!retained) {
            verdict("BLOCKED", "RESEED_SET", index, id->device_id, "no retained schedule (see COMMIT): the L10 event cannot be judged");
            verdict("BLOCKED", "STATUS_SET", index, id->device_id, "no retained schedule (see COMMIT)");
            verdict("BLOCKED", "ONCE", index, id->device_id, "no retained schedule (see COMMIT)");
            verdict("BLOCKED", "RESEED_OFFSET", index, id->device_id, "no retained schedule (see COMMIT)");
        } else {
            ZeroMemory(&ts, sizeof(ts));
            st = avb_ioctl_ntstatus(h, IOCTL_AVB_GET_TIMESTAMP, &ts, sizeof(ts), &ts, sizeof(ts), &information);
            if (st != 0) {
                sprintf_s(why, sizeof(why), "GET_TIMESTAMP failed (ntstatus=0x%08lX): no SET_TIMESTAMP target", (unsigned long)st);
                verdict("INCONCLUSIVE", "RESEED_SET", index, id->device_id, why);
                verdict("INCONCLUSIVE", "STATUS_SET", index, id->device_id, "the reseed was not performed (see RESEED_SET)");
                verdict("INCONCLUSIVE", "ONCE", index, id->device_id, "the reseed was not performed (see RESEED_SET)");
            } else {
                avb_u64 target = ts.timestamp + (avb_u64)META_SET_AHEAD_NS;
                ZeroMemory(&ts, sizeof(ts));
                ts.timestamp = target;
                st = avb_ioctl_ntstatus(h, IOCTL_AVB_SET_TIMESTAMP, &ts, sizeof(ts), &ts, sizeof(ts), &information);
                printf("    [EVIDENCE] SET_TIMESTAMP %llu with the schedule retained: ntstatus=0x%08lX status=0x%X\n", target,
                       (unsigned long)st, ts.status);
                w2 = wall_now_ns();
                query(h, &qb);
                w3 = wall_now_ns();
                print_query("after SET_TIMESTAMP", &qb);
                query(h, &qc);
                print_query("queried again", &qc);
                if (st != 0) {
                    sprintf_s(why, sizeof(why), "SET_TIMESTAMP did not complete (ntstatus=0x%08lX): no reseed to judge", (unsigned long)st);
                    verdict("INCONCLUSIVE", "RESEED_SET", index, id->device_id, why);
                } else {
                    meta_line("RESEED_SET", index, id->device_id, &qa, &qb, 1, "SET_TIMESTAMP (PHC reseed) with a retained schedule");
                }
                stepped = tas_phc_step(META_SET_AHEAD_NS, query_valid(&qa), &qa.q, query_valid(&qb), &qb.q, w2 - w1, w3 - w0);
                printf("    [EVIDENCE] STATUS_SET: PHC %llu -> %llu over %lld to %lld ns of wall time: the +1 s step is %s\n", qa.q.phc_after_ns,
                       qb.q.phc_before_ns, w2 - w1, w3 - w0, stepped ? "measured" : "NOT measured");
                meta_reseed_status("STATUS_SET", index, id->device_id, &qa, &qb, &op, st == 0 && stepped, "SET_TIMESTAMP +1 s");
                meta_line("ONCE", index, id->device_id, &qb, &qc, 0, "a second query after the same event");
            }
            /* RESEED_OFFSET: a PHC offset step with the schedule still retained is another reseed event: +1 once */
            query(h, &qc);
            ZeroMemory(&off, sizeof(off));
            off.offset_ns = META_OFFSET_NS;
            st = avb_ioctl_ntstatus(h, IOCTL_AVB_PHC_OFFSET_ADJUST, &off, sizeof(off), &off, sizeof(off), &information);
            printf("    [EVIDENCE] PHC_OFFSET_ADJUST +%lld ns with the schedule retained: ntstatus=0x%08lX status=0x%X\n",
                   (long long)META_OFFSET_NS, (unsigned long)st, off.status);
            query(h, &qd);
            print_query("after PHC_OFFSET_ADJUST", &qd);
            if (st != 0) {
                sprintf_s(why, sizeof(why), "PHC_OFFSET_ADJUST did not complete (ntstatus=0x%08lX): no event to judge", (unsigned long)st);
                verdict("INCONCLUSIVE", "RESEED_OFFSET", index, id->device_id, why);
            } else {
                meta_line("RESEED_OFFSET", index, id->device_id, &qc, &qd, 1, "PHC offset step with a retained schedule");
            }
        }

        /* DISARM_NOWRITE (L9): a disarm whose device path writes nothing (STATUS_NOT_SUPPORTED: -ENOTSUP) does not advance */
        query(h, &qd);
        ZeroMemory(&dis, sizeof(dis));
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_DISARM_TAS, &dis, sizeof(dis), &dis, sizeof(dis), &information);
        printf("    [EVIDENCE] DISARM_TAS: ntstatus=0x%08lX status=0x%X\n", (unsigned long)st, dis.status);
        query(h, &qe);
        print_query("after DISARM_TAS", &qe);
        if (st == (LONG)STATUS_NOT_SUPPORTED) {
            meta_line("DISARM_NOWRITE", index, id->device_id, &qd, &qe, 0, "DISARM_TAS on its no-write path (STATUS_NOT_SUPPORTED)");
        } else {
            sprintf_s(why, sizeof(why), "DISARM_TAS completed 0x%08lX, not the no-write path this line judges; whether it attempted a "
                      "write is not observable here (generation %llu -> %llu printed)", (unsigned long)st, qd.q.generation, qe.q.generation);
            verdict("INCONCLUSIVE", "DISARM_NOWRITE", index, id->device_id, why);
        }

        /* SETUP_WRITE (L9): a SETUP_TAS that completes STATUS_SUCCESS wrote registers: exactly +1 */
        ZeroMemory(&setup, sizeof(setup));
        setup.config.base_time_s = (uint64_t)((phc2 + BASE_LEAD_NS) / NS_PER_SEC);
        setup.config.cycle_time_s = (uint32_t)(CYCLE_NS / NS_PER_SEC);
        setup.config.cycle_time_ns = (uint32_t)(CYCLE_NS % NS_PER_SEC);
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_SETUP_TAS, &setup, sizeof(setup), &setup, sizeof(setup), &information);
        printf("    [EVIDENCE] SETUP_TAS: ntstatus=0x%08lX status=0x%X\n", (unsigned long)st, setup.status);
        query(h, &qf);
        print_query("after SETUP_TAS", &qf);
        if (st == 0) {
            meta_line("SETUP_WRITE", index, id->device_id, &qe, &qf, 1, "SETUP_TAS that completed STATUS_SUCCESS (registers written)");
        } else {
            sprintf_s(why, sizeof(why), "SETUP_TAS completed 0x%08lX: whether its device path attempted a write is not observable here "
                      "(generation %llu -> %llu printed)", (unsigned long)st, qe.q.generation, qf.q.generation);
            verdict("INCONCLUSIVE", "SETUP_WRITE", index, id->device_id, why);
        }

        /* SETUP_NOWRITE (L9, #503): a SETUP_TAS whose device path attempts no TAS write does not advance. The path is "PHC not
         * running": SYSTIM reads 0 before the first write. SYSTIM is frozen generically (SET_HW_TIMESTAMPING enable=0) and zeroed
         * through the Debug-only WRITE_REGISTER at the SYSTIML/SYSTIMH offsets the driver's HAL reports in QUERY_HW_SNAPSHOT
         * version 2; this test holds no register offset and selects no family. Each setup step that does not establish the
         * frozen zero is named (INCONCLUSIVE), never judged as L9. Owned restoration: the NIC cycle below (bring-up reseeds
         * SYSTIM); timestamping is re-enabled first, reported only */
#ifndef NDEBUG
        {
            AVB_HW_SNAPSHOT_REQUEST_V2 snap2;
            AVB_HW_TIMESTAMPING_REQUEST hts;
            AVB_REGISTER_REQUEST wr;
            QUERY_READ qg, qh;
            const AVB_HWREG_ENTRY *lo, *hi;
            avb_u32 offL = 0, offH = 0;
            LONG wst;

            ZeroMemory(&snap2, sizeof(snap2));
            snap2.version = AVB_HW_SNAPSHOT_VERSION_2;
            information = 0;
            st = avb_ioctl_ntstatus(h, IOCTL_AVB_QUERY_HW_SNAPSHOT, &snap2, sizeof(snap2), &snap2, sizeof(snap2), &information);
            lo = &snap2.entries[AVB_HWREG_SYSTIML - 1];
            hi = &snap2.entries[AVB_HWREG_SYSTIMH - 1];
            printf("    [EVIDENCE] snapshot v2: ntstatus=0x%08lX information=%lu did=0x%04X luid=0x%016llX SYSTIML offset=0x%05X "
                   "value=0x%08X state=%u, SYSTIMH offset=0x%05X value=0x%08X state=%u\n", (unsigned long)st, information,
                   snap2.device_id, snap2.net_luid, lo->offset, lo->value, lo->state, hi->offset, hi->value, hi->state);
            if (st != 0 || information != (DWORD)sizeof(snap2) || snap2.device_id != id->device_id || snap2.net_luid != id->net_luid ||
                lo->state != AVB_HWREG_STATE_VALID || hi->state != AVB_HWREG_STATE_VALID) {
                sprintf_s(why, sizeof(why), "the version-2 snapshot did not report both SYSTIM offsets for this adapter (ntstatus=0x%08lX, "
                          "%lu bytes, states %u/%u): the no-write path cannot be established", (unsigned long)st, information,
                          lo->state, hi->state);
                verdict("INCONCLUSIVE", "SETUP_NOWRITE", index, id->device_id, why);
            } else {
                offL = lo->offset;
                offH = hi->offset;
                ZeroMemory(&hts, sizeof(hts));
                hts.enable = 0;
                hts.timer_mask = 0x1;
                information = 0;
                st = avb_ioctl_ntstatus(h, IOCTL_AVB_SET_HW_TIMESTAMPING, &hts, sizeof(hts), &hts, sizeof(hts), &information);
                printf("    [EVIDENCE] SET_HW_TIMESTAMPING enable=0: ntstatus=0x%08lX TSAUXC 0x%08X -> 0x%08X\n", (unsigned long)st,
                       hts.previous_tsauxc, hts.current_tsauxc);
                wst = (LONG)0xFFFFFFFF;
                if (st == 0) {
                    ZeroMemory(&wr, sizeof(wr));
                    wr.offset = offL;
                    wr.value = 0;
                    wst = avb_ioctl_ntstatus(h, IOCTL_AVB_WRITE_REGISTER, &wr, sizeof(wr), &wr, sizeof(wr), &information);
                    if (wst == 0) {
                        ZeroMemory(&wr, sizeof(wr));
                        wr.offset = offH;
                        wr.value = 0;
                        wst = avb_ioctl_ntstatus(h, IOCTL_AVB_WRITE_REGISTER, &wr, sizeof(wr), &wr, sizeof(wr), &information);
                    }
                    printf("    [EVIDENCE] WRITE_REGISTER SYSTIML(0x%05X)=0, SYSTIMH(0x%05X)=0: ntstatus=0x%08lX\n", offL, offH,
                           (unsigned long)wst);
                }
                ZeroMemory(&snap2, sizeof(snap2));
                snap2.version = AVB_HW_SNAPSHOT_VERSION_2;
                (void)avb_ioctl_ntstatus(h, IOCTL_AVB_QUERY_HW_SNAPSHOT, &snap2, sizeof(snap2), &snap2, sizeof(snap2), &information);
                printf("    [EVIDENCE] SYSTIM read back: SYSTIML=0x%08X (state %u) SYSTIMH=0x%08X (state %u)\n", lo->value, lo->state,
                       hi->value, hi->state);
                if (st != 0 || wst != 0 || lo->state != AVB_HWREG_STATE_VALID || hi->state != AVB_HWREG_STATE_VALID ||
                    lo->value != 0 || hi->value != 0) {
                    sprintf_s(why, sizeof(why), "SYSTIM was not established frozen at 0 (timestamping 0x%08lX, writes 0x%08lX, read back "
                              "0x%08X/0x%08X): the no-write path was not reached", (unsigned long)st, (unsigned long)wst, lo->value,
                              hi->value);
                    verdict("INCONCLUSIVE", "SETUP_NOWRITE", index, id->device_id, why);
                } else {
                    query(h, &qg);
                    print_query("before the no-write SETUP_TAS", &qg);
                    setup.status = 0;
                    information = 0;
                    st = avb_ioctl_ntstatus(h, IOCTL_AVB_SETUP_TAS, &setup, sizeof(setup), &setup, sizeof(setup), &information);
                    printf("    [EVIDENCE] SETUP_TAS with SYSTIM frozen at 0: ntstatus=0x%08lX status=0x%X\n", (unsigned long)st,
                           setup.status);
                    query(h, &qh);
                    print_query("after the no-write SETUP_TAS", &qh);
                    if (st == 0) {
                        sprintf_s(why, sizeof(why), "SETUP_TAS completed STATUS_SUCCESS with SYSTIM frozen at 0: the no-write path was "
                                  "not taken (generation %llu -> %llu printed)", qg.q.generation, qh.q.generation);
                        verdict("INCONCLUSIVE", "SETUP_NOWRITE", index, id->device_id, why);
                    } else {
                        meta_line("SETUP_NOWRITE", index, id->device_id, &qg, &qh, 0,
                                  "SETUP_TAS refused before its first TAS write (SYSTIM frozen at 0)");
                    }
                }
                ZeroMemory(&hts, sizeof(hts));
                hts.enable = 1;
                hts.timer_mask = 0x1;
                st = avb_ioctl_ntstatus(h, IOCTL_AVB_SET_HW_TIMESTAMPING, &hts, sizeof(hts), &hts, sizeof(hts), &information);
                printf("    [EVIDENCE] SET_HW_TIMESTAMPING enable=1 before the cleanup: ntstatus=0x%08lX TSAUXC 0x%08X -> 0x%08X "
                       "(SYSTIM is reseeded by the NIC cycle)\n", (unsigned long)st, hts.previous_tsauxc, hts.current_tsauxc);
            }
        }
#else
        verdict("INCONCLUSIVE", "SETUP_NOWRITE", index, id->device_id,
                "Release build: WRITE_REGISTER is Debug-only, so the L9 no-write path is not executable here (never PASS)");
#endif
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_FAULT) {
        /* Function-71 withdrawal check (D-C, Q 2026-11-21, supplementary resolution on #482/#357): the request this legacy
         * regression always sent (the verified HOLD set with the fault selector FAULT_WRITE) on the withdrawn 80-byte function
         * 71 must be refused as an unserved code, with no output and nothing changed. This proves only that function 71 is
         * refused; it is never fault/rollback evidence, which is --fault-versioned's alone. Each measurement keeps its own
         * validity: a missing one is named, a measured change stays FAIL whatever else is missing */
        QUERY_READ qa;
        DWORD information = 0;
        LONG st;
        BOOL state_ok;
        unsigned differing = 0, unread = 0;

        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        CloseHandle(h2);
        req.reserved = FAULT_WRITE;
        printf("\n  --- function-71 withdrawal: the legacy 80-byte request (fault selector %u) on IOCTL_AVB_TAS_ACTIVATE_LEGACY_FN71 0x%08lX ---\n",
               FAULT_WRITE, (unsigned long)IOCTL_AVB_TAS_ACTIVATE_LEGACY_FN71);
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_LEGACY_FN71, &req, (DWORD)sizeof(req), &req, (DWORD)sizeof(req), &information);
        printf("    [EVIDENCE] function-71 reply: ntstatus=%s0x%08lX information=%lu%s\n", st == (LONG)AVB_NTSTATUS_UNAVAILABLE ? "unavailable " : "",
               (unsigned long)st, information, information == (DWORD)sizeof(req) ? " (the legacy request was served)" : "");
        if (information == (DWORD)sizeof(req)) {
            print_call("served legacy reply", TRUE, ERROR_SUCCESS, &req);
        }
        if (st == (LONG)AVB_NTSTATUS_UNAVAILABLE) {
            verdict("INCONCLUSIVE", "WITHDRAWN", index, id->device_id, "the raw NTSTATUS of the function-71 request was not captured");
        } else if (st == (LONG)STATUS_INVALID_DEVICE_REQUEST && information == 0) {
            verdict("PASS", "WITHDRAWN", index, id->device_id, "function 71 refused as an unserved code (STATUS_INVALID_DEVICE_REQUEST, no output)");
        } else {
            sprintf_s(why, sizeof(why), "function 71 must be withdrawn (STATUS_INVALID_DEVICE_REQUEST, no output); ntstatus=0x%08lX "
                      "information=%lu%s", (unsigned long)st, information, information != 0 ? ": the legacy request was served" : "");
            verdict("FAIL", "WITHDRAWN", index, id->device_id, why);
        }
        /* UNCHANGED: the restoration set against the test's own pre-state query, register by register, and the TAS record */
        query_lookup(h, 0, &qa);
        restoration_set_compare(&qbefore, &qa, &differing, &unread);
        state_ok = read_state(h, &s);
        if (state_ok) { print_state("after the function-71 request", &s); }
        if (differing != 0 || (state_ok && s.armed != AVB_TAS_STATE_CLEAN)) {
            sprintf_s(why, sizeof(why), "a function-71 request must change nothing: %u restoration-set register(s) differ from the pre-state "
                      "query, record %s", differing, state_ok ? (s.armed == AVB_TAS_STATE_CLEAN ? "CLEAN" : "not CLEAN") : "unread");
            verdict("FAIL", "UNCHANGED", index, id->device_id, why);
        } else if (unread != 0 || !state_ok) {
            sprintf_s(why, sizeof(why), "no change measured, but %u of 17 restoration-set register(s) unread and the record %s: missing "
                      "measurement, not a pass", unread, state_ok ? "read" : "unread");
            verdict("INCONCLUSIVE", "UNCHANGED", index, id->device_id, why);
        } else {
            verdict("PASS", "UNCHANGED", index, id->device_id, "17 of 17 restoration-set registers as in the pre-state query, record CLEAN");
        }
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_SUCCRET) {
        /* #460 TC-TASAPI-020: h is the originating open instance, h2 the independent one bound before the operation (closed there) */
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        run_succret(h, h2, index, id, &qbefore, base, frame);
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_FAILRET) {
        /* #379 TC-TASAPI-014: h is the originating open instance, h2 the independent one bound before the operation (closed there) */
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        run_failret(h, h2, index, id, &qbefore, base, frame);
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_FAULTV) {
        /* #482 F1/F2 on the versioned request. Every measurement keeps its own validity rule; a missing one is named, never read
         * as unchanged, and a measured violation stays FAIL whatever else is missing. The owned cleanup below always runs */
        const BOOL f2 = g_fault_case == 2;
        const LONG expected = f2 ? (LONG)STATUS_UNSUCCESSFUL : (LONG)STATUS_IO_DEVICE_ERROR;
        AVB_TAS_OP_REQUEST op;
        IOCTL_VERSION version = {0};
        QUERY_READ qa;
        DWORD br = 0, information = 0;
        LONG st;
        BOOL build_known, debug_driver = FALSE, state_ok, fault_ran, gen_reported, gen_measured;
        avb_u32 armed_after = 0;
        unsigned differing = 0, unread = 0;
        char viol[700], miss[400], reason[1200], status_text[96];

        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        CloseHandle(h2);
        build_known = DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &version, sizeof(version), &version, sizeof(version), &br, NULL) &&
                      br >= sizeof(version);   /* only a complete reply carries Flags */
        if (build_known) {
            debug_driver = (version.Flags & AVB_VERSION_FLAG_DEBUG_BUILD) != 0;
        }
        if (!build_known || !debug_driver) {
            verdict("BLOCKED", "COMPLETION", index, id->device_id, !build_known
                    ? "GET_VERSION gave no complete reply: Debug or Release is unknown, so the fault request is not sent"
                    : "Release driver: debug_fault injection is Debug-only (#365 13.3); the Release refusal of a non-zero debug_fault is "
                      "#368's negative control, not claimed here; the fault request is not sent");
            (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
            return;
        }
        build_op(&op, id->net_luid, &qbefore.q, base, frame);
        op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
        op.debug_fault = (FAULTV_FIRST_SCHEDULE_WRITE & AVB_TAS_DEBUG_FAULT_WRITE_MASK) | (f2 ? AVB_TAS_DEBUG_FAULT_RESTORE : 0u);
        printf("\n  --- %s: IOCTL_AVB_TAS_ACTIVATE_80C, HOLD, the first schedule write fails%s (Debug driver) ---\n", f2 ? "F2" : "F1",
               f2 ? " and the first restore write fails" : ", restore writes not failed");
        printf("    request: op=0x%016llX pre=HOLD base=%lld (PHC %lld, lead %lld ms) cycle=%lld window=%lld..%lld ms frame=%u flags=0x%X "
               "(ACCEPT_UNVERIFIED: authorizes execution, not HARDWARE_VERIFIED) debug_fault=0x%X gen=%llu%s epoch=%llu%s\n",
               op.client_op_id, base, phc, (base - phc) / NS_PER_MS, CYCLE_NS, WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS,
               frame, op.flags, op.debug_fault, op.expected_generation, op.expected_generation == 0 ? " (not reported)" : "",
               op.context_epoch, op.context_epoch == 0 ? " (not reported)" : "");
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &op, sizeof(op), &op, sizeof(op), &information);
        tas_fv_status_text(st != AVB_NTSTATUS_UNAVAILABLE, st, status_text, sizeof(status_text));
        printf("    fault request: %s information=%lu (expected 0x%08lX, no output)\n", status_text, information, (unsigned long)expected);
        fault_ran = st == expected && information == 0;
        state_ok = read_state(h, &s);
        if (state_ok) {
            armed_after = s.armed;
            print_state("after the fault request", &s);
        }
        query(h, &qa);
        print_query("after the fault request", &qa);
        restoration_set_compare(&qbefore, &qa, &differing, &unread);
        printf("    [EVIDENCE] restoration set (DES 12.5, BASET_L/H included): %u of %u compared registers differ from the pre-state "
               "query, %u of 17 unread\n", differing, 17u - unread, unread);
        gen_reported = query_valid(&qbefore) && qbefore.q.generation != 0;
        gen_measured = gen_reported && query_valid(&qa) && qa.q.generation != 0;
        if (!gen_reported) {
            printf("    [EVIDENCE] generation: not reported before the request (0): neither a value nor evidence of a transition\n");
        } else {
            printf("    [EVIDENCE] generation: before %llu, after %s%llu\n", qbefore.q.generation, gen_measured ? "" : "not reported ",
                   query_valid(&qa) ? qa.q.generation : 0ull);
        }

        /* METADATA (#482; Q 2026-11-19): whether setup obtained a valid, current, non-zero generation/epoch pair. Independent of the
         * completion: missing metadata stays nonpassing and visible; the request above carried the query's values as reported */
        if (!query_valid(&qbefore)) {
            verdict("FAIL", "METADATA", index, id->device_id, "the pre-state query is not valid: no current generation and epoch were "
                    "obtained; the control is not established (nothing fabricated)");
        } else if (qbefore.q.generation == 0 || qbefore.q.context_epoch == 0) {
            sprintf_s(reason, sizeof(reason), "the pre-state query reports generation %llu and epoch %llu: 0 is never a valid value, it "
                      "means not reported (#352 L2, #365 13.6 D.1); a valid current non-zero pair is required for the F1/F2 control, "
                      "which is therefore not established; the request carried the reported values, none fabricated",
                      qbefore.q.generation, qbefore.q.context_epoch);
            verdict("FAIL", "METADATA", index, id->device_id, reason);
        } else {
            sprintf_s(reason, sizeof(reason), "generation %llu and epoch %llu from the test's own pre-state query", qbefore.q.generation,
                      qbefore.q.context_epoch);
            verdict("PASS", "METADATA", index, id->device_id, reason);
        }

        /* COMPLETION */
        if (st == AVB_NTSTATUS_UNAVAILABLE) {
            verdict("INCONCLUSIVE", "COMPLETION", index, id->device_id, "the raw NTSTATUS was not captured");
        } else if (st == (LONG)STATUS_INVALID_DEVICE_REQUEST) {
            verdict("FAIL", "COMPLETION", index, id->device_id, "IOCTL_AVB_TAS_ACTIVATE_80C not served (STATUS_INVALID_DEVICE_REQUEST): the "
                    "code is allocated to the adapter's TAS function (#362, #357), so this is FAIL, never SKIP; the fault path was not "
                    "reached");
        } else if (st == (LONG)STATUS_INVALID_DEVICE_STATE && information == 0 && (op.expected_generation == 0 || op.context_epoch == 0)) {
            /* #352 L2 / #365 13.6 D.1: 0 is never a valid generation or epoch; a request carrying the query's unreported (0) metadata
             * is refused STATE_CONFLICT before any write. #369's rule: such a refusal is reported, not judged - the fault path was
             * not reached and nothing is attributed to it */
            verdict("INCONCLUSIVE", "COMPLETION", index, id->device_id, "fault-path attribution not established: STATUS_INVALID_DEVICE_STATE "
                    "with no output for a request carrying the query's generation or epoch 0 - refused before any write (STATE_CONFLICT, "
                    "#352 L2), so the injected fault is not shown to have run; the missing metadata is the separate METADATA failure");
        } else if (fault_ran) {
            verdict("PASS", "COMPLETION", index, id->device_id, f2 ? "STATUS_UNSUCCESSFUL with no output (the record's FAILED_NOT_RESTORED "
                    "is not retrievable yet, #352)" : "STATUS_IO_DEVICE_ERROR with no output (the record's FAILED_RESTORED is not "
                    "retrievable yet, #352)");
        } else {
            sprintf_s(reason, sizeof(reason), "completion ntstatus=0x%08lX information=%lu, expected 0x%08lX (%s) with no output",
                      (unsigned long)st, information, (unsigned long)expected, f2 ? "STATUS_UNSUCCESSFUL" : "STATUS_IO_DEVICE_ERROR");
            verdict("FAIL", "COMPLETION", index, id->device_id, reason);
        }

        if (!f2) {
            /* F1 ROLLBACK: registers at the test's own baseline and the record CLEAN */
            viol[0] = '\0';
            miss[0] = '\0';
            if (differing != 0) {
                sprintf_s(reason, sizeof(reason), "; %u measured restoration-set register(s) differ from the pre-state query (listed above)",
                          differing);
                strcat_s(viol, sizeof(viol), reason);
            }
            /* The record must be CLEAN when restoration is established (#365 R8): here, every restoration-set register measured
             * equal; and always when no write was attempted (fault path not reached). Otherwise a non-CLEAN record is not judged */
            if (!state_ok) {
                strcat_s(miss, sizeof(miss), "; the TAS record (GET_TAS_STATE) was not read");
            } else if (armed_after != AVB_TAS_STATE_CLEAN) {
                if (!fault_ran || (differing == 0 && unread == 0)) {
                    sprintf_s(reason, sizeof(reason), "; the TAS record is not CLEAN (armed=%u) although %s", armed_after,
                              fault_ran ? "every restoration-set register measured equal establishes restoration"
                                        : "the fault path was not reached (no write attempted)");
                    strcat_s(viol, sizeof(viol), reason);
                } else {
                    sprintf_s(reason, sizeof(reason), "; the TAS record is armed=%u while restoration is not established by the "
                              "measurement (registers unread)", armed_after);
                    strcat_s(miss, sizeof(miss), reason);
                }
            }
            if (unread != 0) {
                sprintf_s(reason, sizeof(reason), "; %u of 17 restoration-set register(s) unread before or after (listed above)", unread);
                strcat_s(miss, sizeof(miss), reason);
            }
            if (viol[0] != '\0') {
                sprintf_s(reason, sizeof(reason), "%s%s%s", viol + 2, miss[0] != '\0' ? "; also not measured" : "", miss);
                verdict("FAIL", "ROLLBACK", index, id->device_id, reason);
            } else if (!fault_ran) {
                sprintf_s(reason, sizeof(reason), "not exercised: the fault path was not reached (see COMPLETION), so restoration after a "
                          "failed schedule write is not established; measured: no restoration-set difference, record %s%s%s",
                          state_ok ? "CLEAN" : "unread", miss[0] != '\0' ? "; not measured" : "", miss);
                verdict("INCONCLUSIVE", "ROLLBACK", index, id->device_id, reason);
            } else if (miss[0] != '\0') {
                sprintf_s(reason, sizeof(reason), "no observed violation, but not established: %s", miss + 2);
                verdict("INCONCLUSIVE", "ROLLBACK", index, id->device_id, reason);
            } else {
                verdict("PASS", "ROLLBACK", index, id->device_id, "every restoration-set register equal to the pre-state query, record CLEAN");
            }
            /* F1 GENERATION: exactly one advance for the attempted mutation and its rollback, when reported */
            if (!gen_reported || !gen_measured) {
                verdict("INCONCLUSIVE", "GENERATION", index, id->device_id, !gen_reported
                        ? "the generation was not reported before the request (0): the transition cannot be measured and is not fabricated"
                        : "the generation was reported before the request but not after it");
            } else if (!fault_ran) {
                if (qa.q.generation != qbefore.q.generation) {
                    sprintf_s(reason, sizeof(reason), "the fault path was not reached, yet the generation changed from %llu to %llu",
                              qbefore.q.generation, qa.q.generation);
                    verdict("FAIL", "GENERATION", index, id->device_id, reason);
                } else {
                    verdict("INCONCLUSIVE", "GENERATION", index, id->device_id, "not exercised: the fault path was not reached (see "
                            "COMPLETION); the generation is unchanged");
                }
            } else if (qa.q.generation == qbefore.q.generation + 1) {
                verdict("PASS", "GENERATION", index, id->device_id, "advanced exactly once");
            } else {
                sprintf_s(reason, sizeof(reason), "generation %llu -> %llu, expected exactly one advance for the attempted mutation",
                          qbefore.q.generation, qa.q.generation);
                verdict("FAIL", "GENERATION", index, id->device_id, reason);
            }
        } else {
            /* F2 STATE: the record DIRTY after a failed restore (classification: tas_fv_f2_state, TC-MOCK-058) */
            switch (tas_fv_f2_state(fault_ran, state_ok, armed_after, differing)) {
            case TAS_FV_STATE_DIRTY:
                verdict("PASS", "STATE", index, id->device_id, NULL);
                break;
            case TAS_FV_STATE_NOT_DIRTY:
                sprintf_s(reason, sizeof(reason), "GET_TAS_STATE reports armed=%u, expected DIRTY (2)", armed_after);
                verdict("FAIL", "STATE", index, id->device_id, reason);
                break;
            case TAS_FV_STATE_UNREAD:
                verdict("INCONCLUSIVE", "STATE", index, id->device_id, "the TAS record (GET_TAS_STATE) was not read after the fault request");
                break;
            case TAS_FV_STATE_CHANGED_UNREACHED:
                if (state_ok) {
                    sprintf_s(reason, sizeof(reason), "the fault path was not reached (see COMPLETION), yet the record is armed=%u and %u "
                              "restoration-set register(s) differ from the pre-state query", armed_after, differing);
                } else {
                    sprintf_s(reason, sizeof(reason), "the fault path was not reached (see COMPLETION), yet %u restoration-set register(s) "
                              "differ from the pre-state query (the record was not read; a measured change is not hidden by it)", differing);
                }
                verdict("FAIL", "STATE", index, id->device_id, reason);
                break;
            default:
                verdict("INCONCLUSIVE", "STATE", index, id->device_id, "not exercised: the fault path was not reached (see COMPLETION), so "
                        "DIRTY is not established; measured: record CLEAN, no restoration-set difference");
                break;
            }
            /* F2 REFUSE: a further valid activation with the post-failure metadata (#369's rule) */
            if (!query_valid(&qa)) {
                verdict("BLOCKED", "REFUSE", index, id->device_id, "the query after the fault request failed: no current generation and "
                        "epoch for the further request, which is not sent");
            } else {
                OP_CALL again;
                AVB_TAS_STATE s2;
                QUERY_READ qb;
                unsigned d2 = 0, u2 = 0;
                TAS_FV_REFUSE_EVIDENCE ev;
                BOOL s2_ok;

                ZeroMemory(&again, sizeof(again));
                build_op(&again.sent, id->net_luid, &qa.q, base + CYCLE_NS, frame);
                again.sent.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;   /* debug_fault 0: an otherwise-valid HOLD */
                again.r = again.sent;
                again.status = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &again.r, sizeof(again.r), &again.r, sizeof(again.r),
                                                  &again.got);
                printf("    further request: op=0x%016llX base=%lld debug_fault=0 gen=%llu%s epoch=%llu%s (from the query after the failure)\n",
                       again.sent.client_op_id, base + CYCLE_NS, qa.q.generation, qa.q.generation == 0 ? " (not reported)" : "",
                       qa.q.context_epoch, qa.q.context_epoch == 0 ? " (not reported)" : "");
                print_op("activation after the failure", &again);
                s2_ok = read_state(h, &s2);
                if (s2_ok) { print_state("after the further request", &s2); }
                query(h, &qb);
                print_query("after the further request", &qb);
                restoration_set_compare(&qa, &qb, &d2, &u2);
                printf("    [EVIDENCE] further request: %u of %u compared restoration-set registers differ from the post-failure query, "
                       "%u of 17 unread\n", d2, 17u - u2, u2);
                /* Classification: tas_fv_f2_refuse (TC-MOCK-059) */
                ZeroMemory(&ev, sizeof(ev));
                ev.not_served = again.status == (LONG)STATUS_INVALID_DEVICE_REQUEST;
                ev.status_unavailable = again.status == AVB_NTSTATUS_UNAVAILABLE;
                ev.accepted = again.status == 0;
                ev.output = again.got != 0;
                ev.state_refusal = again.status == (LONG)STATUS_INVALID_DEVICE_STATE;
                ev.record_before = state_ok;
                ev.armed_before = armed_after;
                ev.record_after = s2_ok;
                ev.armed_after = s2_ok ? s2.armed : 0u;
                ev.differing = d2;
                ev.unread = u2;
                ev.fault_ran = fault_ran;
                ev.metadata_reported = qa.q.generation != 0 && qa.q.context_epoch != 0;
                switch (tas_fv_f2_refuse(&ev)) {
                case TAS_FV_REFUSE_NOT_SERVED:
                    verdict("FAIL", "REFUSE", index, id->device_id, "IOCTL_AVB_TAS_ACTIVATE_80C not served (STATUS_INVALID_DEVICE_REQUEST)");
                    break;
                case TAS_FV_REFUSE_STATUS_UNAVAILABLE:
                    sprintf_s(reason, sizeof(reason), "the raw NTSTATUS of the further request was not captured, and no independent "
                              "violation was measured (information=%lu, record %s, %u restoration-set register(s) differ, %u of 17 unread); "
                              "neither a refusal nor an unchanged state is established", again.got, s2_ok && state_ok ? "unchanged" :
                              "not read", d2, u2);
                    verdict("INCONCLUSIVE", "REFUSE", index, id->device_id, reason);
                    break;
                case TAS_FV_REFUSE_CHANGED:
                    tas_fv_status_text(!ev.status_unavailable, again.status, status_text, sizeof(status_text));
                    sprintf_s(reason, sizeof(reason), "the further request must be refused with no output and change nothing: %s "
                              "information=%lu, record %u -> %s%u, %u restoration-set register(s) changed", status_text,
                              again.got, armed_after, s2_ok ? "" : "unread ", s2_ok ? s2.armed : 0u, d2);
                    verdict("FAIL", "REFUSE", index, id->device_id, reason);
                    break;
                case TAS_FV_REFUSE_OTHER_STATUS:
                    sprintf_s(reason, sizeof(reason), "refused with ntstatus=0x%08lX, expected STATUS_INVALID_DEVICE_STATE", (unsigned long)again.status);
                    verdict("FAIL", "REFUSE", index, id->device_id, reason);
                    break;
                case TAS_FV_REFUSE_UNCHANGED_UNESTABLISHED:
                    sprintf_s(reason, sizeof(reason), "STATUS_INVALID_DEVICE_STATE with no output, but the unchanged state is not established "
                              "(record %s, %u of 17 restoration-set registers unread)", s2_ok && state_ok ? "read" : "unread", u2);
                    verdict("INCONCLUSIVE", "REFUSE", index, id->device_id, reason);
                    break;
                case TAS_FV_REFUSE_NOT_DIRTY:
                    verdict("INCONCLUSIVE", "REFUSE", index, id->device_id, "refused with STATUS_INVALID_DEVICE_STATE and nothing changed, but "
                            "the DIRTY precondition was not established (see COMPLETION and STATE)");
                    break;
                case TAS_FV_REFUSE_METADATA_ZERO:
                    verdict("INCONCLUSIVE", "REFUSE", index, id->device_id, "reported, not judged: STATUS_INVALID_DEVICE_STATE with no output "
                            "and the state kept, but the post-failure query reports generation or epoch 0 (not reported, #365 13.6 D.1), so "
                            "NOT_CLEAN cannot be told from STATE_CONFLICT");
                    break;
                default:
                    verdict("PASS", "REFUSE", index, id->device_id, "STATUS_INVALID_DEVICE_STATE, no output, record DIRTY and restoration set "
                            "unchanged");
                    break;
                }
            }
        }
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    if (g_mode == MODE_PASS) {
        /* #370 amendment 2026-11-19: PASS on the versioned request. Under #365's R7 order a header-valid PASS completes
         * STATUS_NOT_IMPLEMENTED with no output before the metadata, schedule, link and tier checks and before any register or
         * PHC access, until ADR-TSN-003 (#363). The state is measured against the proved-clean pre-state; each measurement keeps
         * its own validity rule, a missing one is named and never read as unchanged, and an observed violation stays FAIL even
         * when another measurement is missing. The cleanup below still runs */
        AVB_TAS_OP_REQUEST op;
        QUERY_READ qa;
        DWORD information = 0;
        LONG st;
        BOOL state_ok, gen_reported, gen_measured;
        unsigned differing = 0, unread = 0;
        char viol[700], miss[300], reason[1100];

        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); }
        CloseHandle(h2);
        build_op(&op, id->net_luid, &qbefore.q, base, frame);
        op.pre_activation = AVB_TAS_PRE_PASS;
        printf("\n  --- IOCTL_AVB_TAS_ACTIVATE_80C with PASS (not implemented until ADR-TSN-003 is accepted, #363) ---\n");
        printf("    request: op=0x%016llX pre=PASS base=%lld (PHC %lld, lead %lld ms) cycle=%lld window=%lld..%lld ms frame=%u "
               "flags=0x%X fault=0x%X gen=%llu%s epoch=%llu%s\n", op.client_op_id, base, phc, (base - phc) / NS_PER_MS, CYCLE_NS,
               WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS, frame, op.flags, op.debug_fault, op.expected_generation,
               op.expected_generation == 0 ? " (not reported)" : "", op.context_epoch, op.context_epoch == 0 ? " (not reported)" : "");
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &op, sizeof(op), &op, sizeof(op), &information);
        printf("    PASS request: ntstatus=0x%08lX information=%lu\n", (unsigned long)st, information);
        state_ok = read_state(h, &s);
        if (state_ok) { print_state("after the PASS request", &s); }
        query(h, &qa);
        print_query("after the PASS request", &qa);
        restoration_set_compare(&qbefore, &qa, &differing, &unread);
        printf("    [EVIDENCE] restoration set (DES 12.5, BASET_L/H included): %u of %u compared registers differ from the pre-state "
               "query, %u of 17 unread\n", differing, 17u - unread, unread);
        gen_reported = query_valid(&qbefore) && qbefore.q.generation != 0;
        gen_measured = gen_reported && query_valid(&qa) && qa.q.generation != 0;
        if (!gen_reported) {
            printf("    [EVIDENCE] generation: not reported before the request (0): neither a value nor evidence that it did not "
                   "change; not applicable\n");
        } else {
            printf("    [EVIDENCE] generation: before %llu, after %s%llu\n", qbefore.q.generation, gen_measured ? "" : "not reported ",
                   query_valid(&qa) ? qa.q.generation : 0ull);
        }

        viol[0] = '\0';
        miss[0] = '\0';
        if (st == AVB_NTSTATUS_UNAVAILABLE) {
            strcat_s(miss, sizeof(miss), "; the raw NTSTATUS was not captured");
        } else if (st == (LONG)STATUS_INVALID_DEVICE_REQUEST) {
            strcat_s(viol, sizeof(viol), "; IOCTL_AVB_TAS_ACTIVATE_80C not served (STATUS_INVALID_DEVICE_REQUEST): the code is allocated "
                     "to the adapter's TAS function (#362, #357), so this is FAIL, never SKIP");
        } else if (st != (LONG)STATUS_NOT_IMPLEMENTED || information != 0) {
            sprintf_s(reason, sizeof(reason), "; completion ntstatus=0x%08lX information=%lu, expected STATUS_NOT_IMPLEMENTED with no "
                      "output (a header-valid PASS is recognized before the metadata check under R7, so zero metadata explains "
                      "no other status)", (unsigned long)st, information);
            strcat_s(viol, sizeof(viol), reason);
        }
        if (!state_ok) {
            strcat_s(miss, sizeof(miss), "; the TAS record (GET_TAS_STATE) was not read");
        } else if (s.armed != AVB_TAS_STATE_CLEAN) {
            sprintf_s(reason, sizeof(reason), "; the TAS record is not CLEAN (armed=%u)", s.armed);
            strcat_s(viol, sizeof(viol), reason);
        }
        /* Each register on its own (PR #484 r4626979931): a measured difference is a violation whatever else is unread, and
         * unread registers are a missing measurement whatever was found in the others */
        if (differing != 0) {
            sprintf_s(reason, sizeof(reason), "; %u measured restoration-set register(s) differ from the pre-state query (listed above)",
                      differing);
            strcat_s(viol, sizeof(viol), reason);
        }
        if (unread != 0) {
            sprintf_s(reason, sizeof(reason), "; %u of 17 restoration-set register(s) unread before or after (listed above)", unread);
            strcat_s(miss, sizeof(miss), reason);
        }
        if (gen_reported && !gen_measured) {
            strcat_s(miss, sizeof(miss), "; the generation was reported before the request but not after it");
        } else if (gen_measured && qa.q.generation != qbefore.q.generation) {
            sprintf_s(reason, sizeof(reason), "; the generation changed from %llu to %llu", qbefore.q.generation, qa.q.generation);
            strcat_s(viol, sizeof(viol), reason);
        }
        if (viol[0] != '\0') {
            sprintf_s(reason, sizeof(reason), "%s%s%s", viol + 2, miss[0] != '\0' ? "; also not measured" : "", miss);
            verdict("FAIL", "COMMIT", index, id->device_id, reason);
        } else if (miss[0] != '\0') {
            sprintf_s(reason, sizeof(reason), "no observed violation, but not established: %s", miss + 2);
            verdict("INCONCLUSIVE", "COMMIT", index, id->device_id, reason);
        } else {
            verdict("SKIP_NOT_IMPLEMENTED", "COMMIT", index, id->device_id,
                    "PASS is not implemented until ADR-TSN-003 is accepted (#363, #370 amendment): STATUS_NOT_IMPLEMENTED, no output, "
                    "TAS record CLEAN, restoration set as captured, generation unchanged or not reported; #370's traffic objective "
                    "is not verified by this");
        }
        (void)cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
        return;
    }

    {
        /* The accepted HOLD race (#369 amendments 2026-11-18 and 2026-11-19), judged by tas_hold_commit and tas_hold_generation
         * (tests/ioctl/tas_activate_eval.h, TC-MOCK-062/063) from the two completions and the queries immediately before and after */
        OP_CALL calls[2];
        HANDLE threads[2], go = CreateEventA(NULL, TRUE, FALSE, NULL);
        unsigned success = 0, not_served = 0, k, winner = 0, transitions = 0;
        BOOL armed_ok, race_valid, race_clean;
        LONG armed_race = -1;
        QUERY_READ qr, qa, ql;
        const AVB_TAS_QUERY_HW_REQUEST *pair;
        TAS_HOLD_EVIDENCE ev;
        TAS_HOLD_OUT_EXPECT out;
        TAS_HOLD_COMMIT_CLASS cc;
        TAS_HOLD_GEN_CLASS gc;
        const char *tag;
        char reason[900], detail[300];

        printf("\n  --- IOCTL_AVB_TAS_ACTIVATE_80C from two bound open instances at once ---\n");
        /* The pair the driver compares under its claim, the driver-owned speed and the HOLD tier are measured immediately before the
         * race (as #368's cases are, PR #491 review): the observer trial lies between the proved pre-state and here. When this query
         * is not valid, the proved pre-state's pair is sent as the last observed one and printed NOT measured, never fabricated.
         * The clean prerequisite is measured here again, as the pre-state was proved (PR #492): NOT_CLEAN (#365 R7 step 9) shares
         * STATUS_INVALID_DEVICE_STATE with STATE_CONFLICT, so COMMIT attributes a STATE refusal or judges a success only on an
         * adapter measured clean immediately before the race. Not clean or not measured is reported, and the race still runs */
        race_clean = prove_prestate(h, "immediately before the race", &qr, &armed_race);
        race_valid = query_valid(&qr);
        printf("    [EVIDENCE] clean immediately before the race: %s (GET_TAS_STATE CLEAN and a clean, readable TAS query, as the proved "
               "pre-state; NOT_CLEAN, #365 R7 step 9, shares STATUS_INVALID_DEVICE_STATE with STATE_CONFLICT)\n", race_clean ? "yes" :
               (armed_race < 0 || !race_valid ? "NOT measured" : "no"));
        pair = race_valid ? &qr.q : &qbefore.q;
        if (race_valid) {
            printf("    [EVIDENCE] query before the race: valid; generation=%llu context_epoch=%llu (0 = not reported, never a value, #352 "
                   "R1) link_speed_mbps=%u (driver-owned, 0 = unknown, #351 R2) tier_hold=%u (AVB_TAS_TIER_*, 0 = not reported)\n",
                   qr.q.generation, qr.q.context_epoch, qr.q.link_speed_mbps, qr.q.limits.tier_hold);
        } else {
            printf("    [EVIDENCE] query before the race: NOT valid (ntstatus=0x%08lX information=%lu): pair, speed and tier NOT measured; "
                   "the requests carry the proved pre-state's generation=%llu context_epoch=%llu as the last observed pair\n",
                   (unsigned long)qr.status, qr.got, qbefore.q.generation, qbefore.q.context_epoch);
        }
        /* METADATA (#369 oracle amendment 2026-11-19, #352 R1 L13): once initialized the query reports the context's actual non-zero
         * generation and epoch. A 0 exposes missing implementation (or an unavailable context), never a valid value. Its own line;
         * the race still runs with what was measured */
        if (!race_valid) {
            verdict("INCONCLUSIVE", "METADATA", index, id->device_id, "the query before the race is not valid: generation and epoch "
                    "not measured");
        } else if (qr.q.generation == 0 || qr.q.context_epoch == 0) {
            sprintf_s(reason, sizeof(reason), "the query reports generation=%llu context_epoch=%llu: #352 R1 requires the actual non-zero "
                      "pair of the adapter context (0 = not reported, never a value). The accepted control carries it, so the contract "
                      "requires its refusal as STATE_CONFLICT at R7 step 4 (#352 R1); the actual completions are on the COMMIT "
                      "line", qr.q.generation, qr.q.context_epoch);
            verdict("FAIL", "METADATA", index, id->device_id, reason);
        } else {
            sprintf_s(reason, sizeof(reason), "generation=%llu context_epoch=%llu, both non-zero (#352 R1)", qr.q.generation,
                      qr.q.context_epoch);
            verdict("PASS", "METADATA", index, id->device_id, reason);
        }
        for (k = 0; k < 2; k++) {
            calls[k].h = k == 0 ? h : h2;
            calls[k].go = go;
            build_op(&calls[k].sent, id->net_luid, pair, base, frame);   /* the same schedule, a distinct client_op_id */
            calls[k].sent.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;   /* #362, #365 R4: executes unverified HOLD, never HARDWARE_VERIFIED */
            calls[k].r = calls[k].sent;
            calls[k].status = (LONG)AVB_NTSTATUS_UNAVAILABLE;
            calls[k].got = 0;
            threads[k] = go != NULL ? CreateThread(NULL, 0, op_thread, &calls[k], 0, NULL) : NULL;
        }
        printf("    request: pre=HOLD flags=0x%X (ACCEPT_UNVERIFIED: authorizes execution, not HARDWARE_VERIFIED) base=%lld (PHC %lld, lead "
               "%lld ms) cycle=%lld window=%lld..%lld ms frame=%u gen=%llu%s epoch=%llu%s\n", calls[0].sent.flags, base, phc,
               (base - phc) / NS_PER_MS, CYCLE_NS, WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS, frame, pair->generation,
               pair->generation == 0 ? " (not reported)" : "", pair->context_epoch, pair->context_epoch == 0 ? " (not reported)" : "");
        if (go != NULL) { SetEvent(go); }
        for (k = 0; k < 2; k++) {
            if (threads[k] != NULL) {
                (void)WaitForSingleObject(threads[k], INFINITE);
                CloseHandle(threads[k]);
            }
            print_op(k == 0 ? "instance 1" : "instance 2", &calls[k]);
        }
        if (go != NULL) { CloseHandle(go); }
        /* h2 stays open through LOOKUP: the record is retrieved on the originating open instance (#365 13.1, PR #481) */
        first_after = g_next_seq;
        query(h, &qa);   /* before any further request: GENERATION, COMMIT's isolation and REFUSE's metadata */
        print_query("after the race", &qa);
        st_race = qr;
        st_commit = qa;
        ZeroMemory(&st_pending, sizeof(st_pending));

        ZeroMemory(&ev, sizeof(ev));
        for (k = 0; k < 2; k++) {
            ev.call[k].captured = calls[k].status != AVB_NTSTATUS_UNAVAILABLE;
            ev.call[k].status = calls[k].status;
            ev.call[k].information = calls[k].got;
            ev.call[k].echoed = memcmp(&calls[k].r, &calls[k].sent, offsetof(AVB_TAS_OP_REQUEST, out_flags)) == 0;
            ev.call[k].out_flags = calls[k].r.out_flags;
            ev.call[k].reserved1 = calls[k].r.reserved1;
            if (ev.call[k].captured && calls[k].status == 0) { success++; winner = k; }
            if (ev.call[k].captured && calls[k].status == (LONG)STATUS_INVALID_DEVICE_REQUEST) { not_served++; }
        }
        ev.accept_sent = TRUE;
        ev.pre_valid = race_valid;
        ev.pre_clean = race_clean;
        ev.pre_generation = pair->generation;
        ev.pre_epoch = pair->context_epoch;
        ev.pre_mbps = race_valid ? qr.q.link_speed_mbps : 0u;
        ev.tier_hold = race_valid ? qr.q.limits.tier_hold : 0u;
        ev.post_valid = query_valid(&qa);
        ev.post_generation = ev.post_valid ? qa.q.generation : 0u;
        ev.post_epoch = ev.post_valid ? qa.q.context_epoch : 0u;
        ev.post_mbps = ev.post_valid ? qa.q.link_speed_mbps : 0u;
        out = tas_hold_out_expect(ev.pre_valid, ev.tier_hold);
        cc = tas_hold_commit(&ev);
        gc = tas_hold_generation(&ev, &transitions);
        printf("    [EVIDENCE] race facts: out_flags expectation %s (tier_hold %u%s); query after the race %s generation=%llu "
               "context_epoch=%llu link_speed_mbps=%u\n", out == TAS_HOLD_OUT_BIT0 ? "bit 0 (acceptance acts)" :
               (out == TAS_HOLD_OUT_ZERO ? "0 (acceptance does not act)" : "not judged"), ev.tier_hold,
               race_valid ? "" : ", not measured", ev.post_valid ? "valid" : "NOT valid:", ev.post_generation, ev.post_epoch, ev.post_mbps);

        detail[0] = '\0';
        if (cc == TAS_HOLD_COMMIT_PAIR_CHANGED || cc == TAS_HOLD_COMMIT_SPEED_UNDETERMINED || cc == TAS_HOLD_COMMIT_OUT_UNJUDGED) {
            sprintf_s(detail, sizeof(detail), "before the race %s generation=%llu epoch=%llu speed=%u tier_hold=%u; after it %s "
                      "generation=%llu epoch=%llu speed=%u", race_valid ? "valid" : "NOT measured", ev.pre_generation, ev.pre_epoch,
                      ev.pre_mbps, ev.tier_hold, ev.post_valid ? "valid" : "NOT measured", ev.post_generation, ev.post_epoch, ev.post_mbps);
        }
        switch (cc) {
        case TAS_HOLD_COMMIT_PASS:
            sprintf_s(reason, sizeof(reason), "one complete STATUS_SUCCESS reply (144 bytes, inputs echoed, reserved1 0, out_flags 0x%X as "
                      "tier_hold %u requires, #365 R4) and one STATUS_DEVICE_BUSY or STATUS_INVALID_DEVICE_STATE with no output; an "
                      "accepted unverified commit is not HARDWARE_VERIFIED and does not establish K2 (#352)", calls[winner].r.out_flags,
                      ev.tier_hold);
            break;
        case TAS_HOLD_COMMIT_NOT_SERVED:
            sprintf_s(reason, sizeof(reason), "IOCTL_AVB_TAS_ACTIVATE_80C not served (STATUS_INVALID_DEVICE_REQUEST on %u of 2 calls): the "
                      "code is allocated to the adapter's TAS function (#362, #357), so this is FAIL, never SKIP", not_served);
            break;
        case TAS_HOLD_COMMIT_BAD_SUCCESS:
            sprintf_s(reason, sizeof(reason), "a STATUS_SUCCESS reply is not complete (#365 13.2, R4): Information 144, inputs echoed, "
                      "reserved1 0 and no out_flags bit but bit 0 are required; see the two calls above");
            break;
        case TAS_HOLD_COMMIT_OUT_FLAGS:
            sprintf_s(reason, sizeof(reason), "out_flags 0x%X, but tier_hold %u requires %s: AVB_TAS_OUT_UNVERIFIED_CONFIG_ACTIVE is set "
                      "exactly when unverified acceptance acted (#365 R4), not because the flag was sent", calls[winner].r.out_flags,
                      ev.tier_hold, out == TAS_HOLD_OUT_BIT0 ? "bit 0" : "0");
            break;
        case TAS_HOLD_COMMIT_ZERO_ACCEPTED:
            sprintf_s(reason, sizeof(reason), "a request carrying generation=%llu context_epoch=%llu (0 = not reported) completed "
                      "STATUS_SUCCESS: #352 R1 requires a zero pair to be refused STATE_CONFLICT at R7 step 4", ev.pre_generation, ev.pre_epoch);
            break;
        case TAS_HOLD_COMMIT_TWO_SUCCESSES:
            sprintf_s(reason, sizeof(reason), "both calls completed STATUS_SUCCESS: the non-waiting per-adapter claim must admit "
                      "only one (#365 R7 step 3)");
            break;
        case TAS_HOLD_COMMIT_TIER_REFUSED:
            sprintf_s(reason, sizeof(reason), "STATUS_REQUEST_NOT_ACCEPTED although both requests carried AVB_TAS_F_ACCEPT_UNVERIFIED: "
                      "with it the driver must execute the HOLD operation (#365 R4, #362); no longer an undecided tier policy");
            break;
        case TAS_HOLD_COMMIT_R5:
            sprintf_s(reason, sizeof(reason), "STATUS_IO_TIMEOUT or STATUS_IO_DEVICE_ERROR with no output: #365 R5 maps BASE_PASSED to "
                      "STATUS_IO_TIMEOUT and COMMITTED_UNTIMED to STATUS_IO_DEVICE_ERROR, which R8's FAILED_RESTORED shares, so that status "
                      "does not detail the outcome; no complete commit (the adapter may hold a schedule, the owned cleanup follows)");
            break;
        case TAS_HOLD_COMMIT_META_ZERO:
            sprintf_s(reason, sizeof(reason), "both refused STATUS_INVALID_DEVICE_STATE: the requests carried generation=%llu "
                      "context_epoch=%llu (0 = not reported), which #352 R1 requires to be refused STATE_CONFLICT; the missing metadata (see "
                      "METADATA) is the likely cause, not an excuse: no commit", ev.pre_generation, ev.pre_epoch);
            break;
        case TAS_HOLD_COMMIT_STATE_REFUSED:
            sprintf_s(reason, sizeof(reason), "refused STATUS_INVALID_DEVICE_STATE although the pair sent (generation=%llu "
                      "context_epoch=%llu) was measured unchanged before and after the race on an adapter measured clean immediately "
                      "before it: no commit",
                      ev.pre_generation, ev.pre_epoch);
            break;
        case TAS_HOLD_COMMIT_NOT_READY:
            sprintf_s(reason, sizeof(reason), "refused STATUS_DEVICE_NOT_READY although the driver-owned speed was measured %u Mbit/s "
                      "before and after the race (#351 R2): no commit", ev.pre_mbps);
            break;
        case TAS_HOLD_COMMIT_OUT_UNJUDGED:
            sprintf_s(reason, sizeof(reason), "one complete STATUS_SUCCESS reply (out_flags 0x%X) and one BUSY or STATE refusal, but "
                      "whether unverified acceptance acted is not measured (%s), so out_flags is reported, not judged (#365 R4); never "
                      "PASS", calls[winner].r.out_flags, detail);
            break;
        case TAS_HOLD_COMMIT_PAIR_CHANGED:
            sprintf_s(reason, sizeof(reason), "refused STATUS_INVALID_DEVICE_STATE, but the pair the driver compared under its claim is "
                      "not determined: %s", detail);
            break;
        case TAS_HOLD_COMMIT_SPEED_UNDETERMINED:
            sprintf_s(reason, sizeof(reason), "refused STATUS_DEVICE_NOT_READY, but the driver-owned speed it sampled is not determined "
                      "(#351 R2: NOT_READY is the defined refusal of an unknown speed): %s", detail);
            break;
        case TAS_HOLD_COMMIT_NOT_CAPTURED:
            sprintf_s(reason, sizeof(reason), "a raw NTSTATUS was not captured (no driver completion observed) and no violation was "
                      "observed: not established");
            break;
        case TAS_HOLD_COMMIT_CLEAN_UNDETERMINED:
            sprintf_s(reason, sizeof(reason), "%s, but the adapter was %s immediately before the race (GET_TAS_STATE CLEAN and a clean, "
                      "readable TAS query): NOT_CLEAN (#365 R7 step 9) shares STATUS_INVALID_DEVICE_STATE with STATE_CONFLICT, so the "
                      "outcome is not attributed; see the evidence above", success != 0 ? "one complete STATUS_SUCCESS reply and one "
                      "BUSY or STATE refusal" : "refused STATUS_INVALID_DEVICE_STATE with the pair measured unchanged",
                      armed_race < 0 || !race_valid ? "not measured clean" : "measured NOT clean");
            break;
        default:
            sprintf_s(reason, sizeof(reason), "expected exactly one complete STATUS_SUCCESS reply and one STATUS_DEVICE_BUSY or "
                      "STATUS_INVALID_DEVICE_STATE with no output; see the two calls above%s", ev.pre_generation == 0 ||
                      ev.pre_epoch == 0 ? " (the requests carried generation or epoch 0, which #352 R1 requires to be refused STATE_CONFLICT; see "
                      "METADATA)" : "");
            break;
        }
        tag = cc == TAS_HOLD_COMMIT_PASS ? "PASS" : (cc == TAS_HOLD_COMMIT_OUT_UNJUDGED || cc == TAS_HOLD_COMMIT_PAIR_CHANGED ||
              cc == TAS_HOLD_COMMIT_SPEED_UNDETERMINED || cc == TAS_HOLD_COMMIT_NOT_CAPTURED ||
              cc == TAS_HOLD_COMMIT_CLEAN_UNDETERMINED ? "INCONCLUSIVE" : "FAIL");
        verdict(tag, "COMMIT", index, id->device_id, reason);

        /* The schedule is committed when exactly one call completed STATUS_SUCCESS with the 144-byte reply; its output fields are
         * COMMIT's to judge, so a wrong output never suppresses the independent STATE, REFUSE and WIRE observations */
        committed = success == 1 && calls[winner].got == sizeof(calls[winner].r);
        if (committed) {
            req_op = calls[winner].sent;
            printf("    [EVIDENCE] the competing request carried the same schedule: after the commit its own hardware effect cannot be "
                   "separated from the winner's; the query after the race is evidence of one schedule, not proof that the refusal wrote "
                   "nothing\n");
            armed_ok = read_state(h, &s);
            if (armed_ok) { print_state("after the activation", &s); }
            verdict(armed_ok && state_matches(&s, base) ? "PASS" : "FAIL", "STATE", index, id->device_id,
                    armed_ok && state_matches(&s, base) ? NULL : "GET_TAS_STATE does not report ARMED with the requested gate list");
            if (!query_valid(&qa)) {
                /* The further request carries the generation and epoch of the test's own query (#369 amendment); after the commit
                 * that is this query, so without it the request has no current metadata and is not sent (PR #481) */
                verdict("BLOCKED", "REFUSE", index, id->device_id, "the query after the commit failed: no current generation and "
                        "epoch for the further request, which is not sent");
            } else {
                /* NOT_CLEAN and STATE_CONFLICT both complete STATUS_INVALID_DEVICE_STATE (#365 13.3, 13.4), so a refusal is attributed
                 * to the armed state only when the request carried reported post-commit metadata (0 = not reported, #365 12.2
                 * offset 88; unknown values are not wildcards, #369). Acceptance, output or a changed schedule fails whatever the
                 * metadata: an armed adapter must refuse and keep its schedule (#369 REFUSE). The request carries the acceptance
                 * flag, so R7's NOT_CLEAN (step 9) is reached after the tier step (8) */
                OP_CALL again;
                BOOL meta_ok = qa.q.generation != 0 && qa.q.context_epoch != 0, refused;
                ZeroMemory(&again, sizeof(again));
                build_op(&again.sent, id->net_luid, &qa.q, base + CYCLE_NS, frame);
                again.sent.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
                again.r = again.sent;
                again.status = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &again.r, sizeof(again.r), &again.r, sizeof(again.r), &again.got);
                printf("    further request: base=%lld flags=0x%X gen=%llu epoch=%llu (from the query after the commit)\n", base + CYCLE_NS,
                       again.sent.flags, qa.q.generation, qa.q.context_epoch);
                print_op("activation on the armed adapter", &again);
                armed_ok = read_state(h, &s);
                refused = again.status == (LONG)STATUS_INVALID_DEVICE_STATE && again.got == 0 && armed_ok && state_matches(&s, base);
                if (refused && meta_ok) {
                    verdict("PASS", "REFUSE", index, id->device_id, NULL);
                } else if (refused) {
                    verdict("INCONCLUSIVE", "REFUSE", index, id->device_id, "reported, not judged: STATUS_INVALID_DEVICE_STATE with no "
                            "output and the schedule kept, but the query after the commit reports generation or epoch 0 (not reported, "
                            "#352 R1), so NOT_CLEAN cannot be told from STATE_CONFLICT");
                } else {
                    verdict("FAIL", "REFUSE", index, id->device_id, "an armed adapter must refuse activation with "
                            "STATUS_INVALID_DEVICE_STATE, no output, and keep the reported schedule");
                }
            }
            query_lookup(calls[winner].h, req_op.client_op_id, &ql);
            printf("    [EVIDENCE] LOOKUP: query on the committing open instance (%s) with client_op_id 0x%016llX: ntstatus=0x%08lX "
                   "information=%lu lookup_result=%u (the producer stage expects NOT_IMPLEMENTED 4; success-record retrieval is #460, "
                   "not asserted here)\n", winner == 0 ? "instance 1" : "instance 2", req_op.client_op_id, (unsigned long)ql.status, ql.got,
                   query_valid(&ql) ? ql.q.lookup_result : 0u);
            query(h, &st_pending);   /* STATUS_PENDING: after the refused requests, which must not cost the retained commit */
            print_status("before BaseT", &st_pending);
        } else {
            const char *no = success != 0 ? "no single complete commit was established (see COMMIT); the adapter may hold a schedule, "
                                            "the owned cleanup follows" : "no committed schedule (see COMMIT)";
            verdict("BLOCKED", "STATE", index, id->device_id, no);
            verdict("BLOCKED", "REFUSE", index, id->device_id, no);
            printf("    [EVIDENCE] LOOKUP: not queried, %s\n", no);
        }
        CloseHandle(h2);

        /* GENERATION across the race (#352 R1 L2/L7/L9), from the queries immediately before and after it */
        switch (gc) {
        case TAS_HOLD_GEN_PASS:
            sprintf_s(reason, sizeof(reason), "generation %llu -> %llu in context %llu: %u transition(s), one per commit and none per "
                      "refusal before any write (#352 R1)", ev.pre_generation, ev.post_generation, ev.pre_epoch, transitions);
            break;
        case TAS_HOLD_GEN_FAIL:
            if (ev.post_generation < ev.pre_generation) {
                sprintf_s(reason, sizeof(reason), "generation %llu -> %llu in context %llu: a decrease (never, #352 R1 L12)",
                          ev.pre_generation, ev.post_generation, ev.pre_epoch);
            } else {
                sprintf_s(reason, sizeof(reason), "generation %llu -> %llu in context %llu, expected +%u: one per write-attempting "
                          "mutation and none per refusal before any write (#352 R1 L2/L7/L9)", ev.pre_generation, ev.post_generation,
                          ev.pre_epoch, transitions);
            }
            break;
        case TAS_HOLD_GEN_PRE_UNREPORTED:
            sprintf_s(reason, sizeof(reason), "not judged: the query before the race %s (0 = not reported, never a value; METADATA "
                      "carries it)", race_valid ? "reports generation or epoch 0" : "is not valid");
            break;
        case TAS_HOLD_GEN_POST_UNREPORTED:
            sprintf_s(reason, sizeof(reason), "not judged: the query after the race %s (0 = not reported, never a value)",
                      ev.post_valid ? "reports generation or epoch 0" : "is not valid");
            break;
        case TAS_HOLD_GEN_EPOCH_CHANGED:
            sprintf_s(reason, sizeof(reason), "not judged: the context epoch changed across the race (%llu -> %llu), another adapter "
                      "context (#352 R1 L11)", ev.pre_epoch, ev.post_epoch);
            break;
        default:
            sprintf_s(reason, sizeof(reason), "not judged: a completion's write attempt is not established (not captured, or a status "
                      "shared by outcomes before and after a write, #365 R5/R8); generation %llu -> %llu", ev.pre_generation,
                      ev.post_generation);
            break;
        }
        verdict(gc == TAS_HOLD_GEN_PASS ? "PASS" : (gc == TAS_HOLD_GEN_FAIL ? "FAIL" : "INCONCLUSIVE"), "GENERATION", index,
                id->device_id, reason);
    }

    if (committed && wire) {
        DWORD start = GetTickCount();
        long long now = 0;
        unsigned n, seq, end;
        char reason[256];

        printf("\n  --- Tagged frames across BaseT ---\n");
        while (GetTickCount() - start < SEND_BOUND_MS && (!read_phc(h, &now) || now < base + SEND_CYCLES_AFTER * CYCLE_NS + CYCLE_NS / 2)) {
            if (send_tagged(sock, nonce) == SEND_FAILED) {
                raw_send_failed++;
            }
            Sleep(SEND_PERIOD_MS);
        }
        Sleep(DRAIN_MS);
        wire_counts(&captured, &from_target);
        anchor_ok = take_anchor(h, &after_anchor, "after");
        wire_stop();
        closesocket(sock);
        sock = INVALID_SOCKET;
        n = collect_frames(first_after, g_next_seq, &before_anchor, &after_anchor, frames);
        /* Raw counts from the capture, independent of the PHC mapping; the cleanup's TX probe reuses the capture arrays */
        end = g_next_seq < WIRE_MAX_FRAMES ? g_next_seq : WIRE_MAX_FRAMES;
        for (seq = first_after; seq < end; seq++) {
            raw_sent++;
            raw_seen += g_wire_seen[seq] != 0;
        }
        mapped = anchor_ok && n == raw_sent;
        wclass = tas_act_wire(AVB_TAS_PRE_HOLD, frames, n, captured != 0, base, CYCLE_NS, WINDOW_START_NS, WINDOW_END_NS, TAS_ACT_EDGE_MARGIN_NS, &wc);
        printf("    wire: %s frames=%u seen=%u early=%u heldBeforeBase=%u flowed=%u released=%u inside=%u nearEdge=%u outside=%u captured=%ld "
               "fromTarget=%ld\n", tas_act_wire_name(wclass), wc.frames, wc.seen, wc.early, wc.held_before_base, wc.flowed, wc.released, wc.inside,
               wc.near_edge, wc.outside, captured, from_target);
        sprintf_s(reason, sizeof(reason), "%s; see the wire line", tas_act_wire_name(wclass));
        verdict(wclass == TAS_ACT_WIRE_GATED ? "PASS" : (wclass == TAS_ACT_WIRE_UNOBSERVED ? "INCONCLUSIVE" : "FAIL"), "WIRE", index, id->device_id,
                wclass == TAS_ACT_WIRE_GATED ? NULL : reason);
    } else {
        if (wire) { wire_stop(); }
        if (sock != INVALID_SOCKET) { closesocket(sock); sock = INVALID_SOCKET; }
        verdict("BLOCKED", "WIRE", index, id->device_id, !committed ? "no committed schedule (see COMMIT)" : "no established wire observer (see OBSERVER)");
    }
    check_status(h, index, id, committed, &req_op, &st_race, &st_commit, &st_pending, &stats, &row);
    restore = cleanup_and_verify(h, index, id, ipv4, &stats, phc, qpc, &qbefore);
    g_cleanup_link_was_up = TRUE;
    if (g_mode == MODE_HOLD && committed && wire) {
        /* HOLD characterization: measurements only, no verdict, not EG-02 qualification. The raw counts come from the capture
         * itself: lost = tagged frames sent after the activation and not seen. The baseline pair is the capture's own loss before
         * any mutation. The timing counts need the PHC mapping; without it they are reported unavailable, never as zeros. Near-edge
         * arrivals are counted apart from inside and outside by the classifier; released is a subset of the first window */
        printf("    [EVIDENCE] HOLD characterization: sent=%u sendFailed=%u seen=%u lost=%u captured=%ld fromTarget=%ld baselineSent=%u "
               "baselineSendFailed=%u baselineSeen=%u restoration=%s\n", raw_sent, raw_send_failed, raw_seen, raw_sent - raw_seen,
               captured, from_target, sent, send_failed, seen,
               restore == TAS_ACT_RESTORE_COMPLETE ? "COMPLETE" : (restore == TAS_ACT_RESTORE_UNVERIFIED ? "UNVERIFIED" : "INCOMPLETE"));
        if (mapped) {
            printf("    [EVIDENCE] HOLD characterization timing (PHC-mapped): wire=%s frames=%u seen=%u early=%u released=%u inside=%u "
                   "nearEdge=%u outside=%u\n", tas_act_wire_name(wclass), wc.frames, wc.seen, wc.early, wc.released, wc.inside,
                   wc.near_edge, wc.outside);
        } else {
            printf("    [EVIDENCE] HOLD characterization timing: unavailable, the PHC mapping failed (after anchor %s, %u of %u frames "
                   "mapped); early, released, inside, nearEdge and outside are not reported. The WIRE verdict above is unchanged\n",
                   anchor_ok ? "read" : "not read", wc.frames, raw_sent);
        }
        printf("    [EVIDENCE] HOLD characterization limits: the driver's register write order is not observable by this test "
               "(#365 13.5 records the source order); capture = passive Npcap, software timestamps on the host clock, through a "
               "switch, mapped to PHC time through the two anchors above (see their bracketUs); arrivals within %lld ms of a window "
               "edge are nearEdge and decide nothing; one frame every %d ms; cycle %lld ms, window %lld..%lld ms. 0 outside does not "
               "by itself prove that no frame left outside a hardware window\n", TAS_ACT_EDGE_MARGIN_NS / NS_PER_MS, SEND_PERIOD_MS,
               CYCLE_NS / NS_PER_MS, WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS);
    }
}

/* --phc-hold-control (#505, TC-TASACT-HOLDCTL-001): the Debug-only one-shot PHC reseed hold control. Independent handles, each
 * bound to the adapter under test: one for control (ARM/QUERY/DISARM), one per PHC reseed (a worker thread), one for ACTIVATE.
 * Each line is its own measurement; a prerequisite that is not established makes the dependent line INCONCLUSIVE, never PASS */
typedef struct {
    avb_u64 luid;
    INT64 offset_ns;
    BOOL opened;
    LONG st;
    avb_u32 status;
    DWORD ms;
    LONGLONG q0, q1;   /* #505 teardown evidence: QPC immediately before the IOCTL was sent and after it returned (0: not sent) */
    BOOL closed;       /* the worker's own handle was closed (CloseHandle succeeded) */
} HOLDCTL_PHC_JOB;

static DWORD WINAPI holdctl_phc_worker(LPVOID p)
{
    HOLDCTL_PHC_JOB *job = (HOLDCTL_PHC_JOB *)p;
    AVB_OFFSET_REQUEST off;
    DWORD info = 0, t0;
    LARGE_INTEGER q;
    HANDLE h = open_bound(GENERIC_READ | GENERIC_WRITE, job->luid);

    job->opened = (h != INVALID_HANDLE_VALUE);
    job->st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    if (!job->opened) {
        return 0;
    }
    ZeroMemory(&off, sizeof(off));
    off.offset_ns = job->offset_ns;
    t0 = GetTickCount();
    QueryPerformanceCounter(&q);
    job->q0 = q.QuadPart;
    job->st = avb_ioctl_ntstatus(h, IOCTL_AVB_PHC_OFFSET_ADJUST, &off, sizeof(off), &off, sizeof(off), &info);
    QueryPerformanceCounter(&q);
    job->q1 = q.QuadPart;
    job->ms = GetTickCount() - t0;
    job->status = off.status;
    job->closed = CloseHandle(h);
    return 0;
}

#ifndef NDEBUG
static LONG holdctl(HANDLE h, avb_u32 action, avb_u32 hold_ms, avb_u32 timeout_ms, AVB_DEBUG_PHC_HOLD_REQUEST *out, DWORD *info)
{
    LONG st;

    ZeroMemory(out, sizeof(*out));
    out->version = AVB_DEBUG_PHC_HOLD_VERSION;
    out->action = action;
    out->hold_ms = hold_ms;
    out->arm_timeout_ms = timeout_ms;
    *info = 0;
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_DEBUG_PHC_RESEED_HOLD, out, sizeof(*out), out, sizeof(*out), info);
    return st;
}

static void holdctl_print(const char *label, LONG st, DWORD info, const AVB_DEBUG_PHC_HOLD_REQUEST *r)
{
    printf("    [EVIDENCE] %s: ntstatus=0x%08lX information=%lu", label, (unsigned long)st, (unsigned long)info);
    if (st == 0) {
        printf(" arm=%llu state=%u holds=%u src=%u rc=%d luid=0x%016llX epoch=%llu seq armed=%llu hold=%llu..%llu write=%llu..%llu "
               "act=%llu/%llu op=0x%016llX res=0x%X elapsed_us=%u", r->arm_id, r->state, r->holds_completed, r->phc_source, r->phc_rc,
               r->net_luid, r->context_epoch, r->armed_seq, r->hold_begin_seq, r->hold_end_seq, r->phc_write_enter_seq,
               r->phc_write_done_seq, r->activate_arrival_seq, r->activate_commit_seq, r->activate_op_id, r->activate_result,
               r->hold_elapsed_us);
    }
    printf("\n");
}

/* Test-owned restoration evidence: the version-1 register snapshot of the bound adapter (#456) and a PHC/QPC pair. The PHC is
 * a running clock, so its restoration is judged as continuity against its course measured before the first mutation (#505 r13;
 * before r13: against wall time), never from the sum of the steps sent */
#define HOLDCTL_PHC_TOLERANCE_NS (1000000LL)   /* 1 ms: detects a lost step back or a reseed, not residual offsets of a few us */
#define HOLDCTL_IDLE_CONTROL_MS  2000u         /* #505 r11: the idle control, about as long as the CLEANUP span (1.7-1.9 s on hardware) */
#define HOLDCTL_RUN_PROBE_MS     50u           /* #505 r11: the V2 running probe of the pre-state, as the GET_TIMESTAMP probe */

typedef struct {
    BOOL snap_ok;
    AVB_HW_SNAPSHOT_REQUEST snap;
    BOOL phc_ok;
    long long phc;
    LARGE_INTEGER qpc;
    BOOL phc_running;   /* pre-state only: the PHC advanced by more than half the wall time across a 50 ms probe */
} HOLDCTL_STATE;

static void holdctl_capture(HANDLE h, HOLDCTL_STATE *s, BOOL probe_rate)
{
    DWORD info = 0;
    LONG st;
    long long phc2 = 0;

    ZeroMemory(s, sizeof(*s));
    s->snap.version = AVB_HW_SNAPSHOT_VERSION;
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_QUERY_HW_SNAPSHOT, &s->snap, sizeof(s->snap), &s->snap, sizeof(s->snap), &info);
    s->snap_ok = (st == 0 && info == sizeof(s->snap) && s->snap.status == 0 && s->snap.count == AVB_HWREG_COUNT);
    s->phc_ok = read_phc(h, &s->phc);
    QueryPerformanceCounter(&s->qpc);
    if (probe_rate && s->phc_ok) {
        Sleep(50);
        s->phc_running = read_phc(h, &phc2) && (phc2 - s->phc) > 25LL * NS_PER_MS;
    }
}

/* Every snapshot register id is accounted for, none skipped silently: VALID on both sides is compared (a different value is
 * a difference); the same not-applicable state on both sides (NOT_IN_SSOT, NO_HAL, NO_MMIO) is not applicable; READ_FAILED on
 * either side or a state that changed between before and after is unmeasured. Each difference and each unmeasured id is
 * printed. Returns the number of differences; -1 when a snapshot itself is missing (everything unmeasured) */
static int holdctl_regs_differing(const HOLDCTL_STATE *a, const HOLDCTL_STATE *b, unsigned *compared, unsigned *not_applicable,
                                  unsigned *unmeasured)
{
    unsigned i;
    int differing = 0;

    *compared = 0;
    *not_applicable = 0;
    *unmeasured = 0;
    if (!a->snap_ok || !b->snap_ok) {
        *unmeasured = AVB_HWREG_COUNT;
        return -1;
    }
    for (i = 0; i < AVB_HWREG_COUNT; i++) {
        const AVB_HWREG_ENTRY *x = &a->snap.entries[i], *y = &b->snap.entries[i];
        if (x->state == AVB_HWREG_STATE_VALID && y->state == AVB_HWREG_STATE_VALID) {
            (*compared)++;
            if (x->value != y->value) {
                differing++;
                printf("    [EVIDENCE] register id %u (offset 0x%05X) before=0x%08X after=0x%08X\n", x->id, x->offset, x->value, y->value);
            }
        } else if (x->state == y->state && x->state != AVB_HWREG_STATE_READ_FAILED) {
            (*not_applicable)++;
        } else {
            (*unmeasured)++;
            printf("    [EVIDENCE] register id %u unmeasured: state before %u, after %u\n", x->id, x->state, y->state);
        }
    }
    return differing;
}

/* #505 r4: test-owned restoration of TRGTTIML0/H0 before CLEANUP's verification. The I226 changes both at every PHC_OFFSET_ADJUST
 * and in no step-free interval (2026-12-03, runs 170450, 174916, 191927): the test's own steps changed them, so the test writes back
 * the pre-state values, low word first, through the Debug-only WRITE_REGISTER at the offsets the driver's snapshot reports (no device
 * offset in the test). Only these two ids, and only when both snapshots read them VALID and they differ; every other register is
 * left to the unchanged compare. Nothing here is a verdict: CLEANUP's own snapshot compare verifies the result independently */
static void holdctl_restore_trgttim(HANDLE h, const HOLDCTL_STATE *pre)
{
    static const avb_u32 ids[] = { AVB_HWREG_TRGTTIML0, AVB_HWREG_TRGTTIMH0 };
    HOLDCTL_STATE now;
    unsigned i, k;

    holdctl_capture(h, &now, FALSE);
    if (!pre->snap_ok || !now.snap_ok) {
        printf("    [EVIDENCE] TRGTTIML0/H0 restoration not attempted: snapshot %s before, %s now\n", pre->snap_ok ? "read" : "NOT read",
               now.snap_ok ? "read" : "NOT read");
        return;
    }
    for (k = 0; k < sizeof(ids) / sizeof(ids[0]); k++) {
        for (i = 0; i < AVB_HWREG_COUNT; i++) {
            const AVB_HWREG_ENTRY *x = &pre->snap.entries[i], *y = &now.snap.entries[i];
            AVB_REGISTER_REQUEST wr;
            DWORD info = 0;
            LONG st;

            if (x->id != ids[k]) {
                continue;
            }
            if (x->state != AVB_HWREG_STATE_VALID || y->state != AVB_HWREG_STATE_VALID || y->id != x->id) {
                printf("    [EVIDENCE] register id %u: not restored (state before %u, now %u)\n", x->id, x->state, y->state);
            } else if (x->value == y->value) {
                printf("    [EVIDENCE] register id %u (offset 0x%05X): unchanged 0x%08X, nothing written\n", x->id, x->offset, x->value);
            } else {
                ZeroMemory(&wr, sizeof(wr));
                wr.offset = x->offset;
                wr.value = x->value;
                st = avb_ioctl_ntstatus(h, IOCTL_AVB_WRITE_REGISTER, &wr, sizeof(wr), &wr, sizeof(wr), &info);
                printf("    [EVIDENCE] register id %u (offset 0x%05X): 0x%08X written back to its pre-state 0x%08X through WRITE_REGISTER: "
                       "ntstatus=0x%08lX information=%lu status=0x%X\n", x->id, x->offset, y->value, x->value, (unsigned long)st,
                       (unsigned long)info, wr.status);
            }
        }
    }
}

/* Diagnostic anchors (#505 I226 drift plan, Q 2026-11-22): evidence only, never a verdict. Each anchor reads the PHC three times
 * through GET_CLOCK_CONFIG and three times through GET_TIMESTAMP (both read-only, routed to the handle's bound adapter), each
 * read bracketed by QPC. A failed read, a wrong length or a non-success status is never the anchor's measurement. Neither
 * reply reports a software fallback (stated in the output); each anchor also takes one V2 cross-timestamp that reports the source
 * of its own sample (#505 r3, HOLDCTL_HWREAD). The extra reads change the test's timing. */
#define HOLDCTL_DIAG_READS   AVB_PARAM_TASACT_HOLDCTL_DIAG_READS
#define HOLDCTL_DIAG_ANCHORS 16

typedef struct {
    LONG st;
    DWORD info;
    avb_u32 status;
    long long phc;
    LONGLONG q0, q1;   /* QPC ticks before and after the IOCTL */
} HOLDCTL_DIAG_READ;

/* #505 r3: one IOCTL_AVB_PHC_CROSSTIMESTAMP_V2 (#340) on a bound handle; the driver routes it to the handle's adapter (FsContext,
 * src/device.c), not by adapter_index. Its time value and its source come from ONE get_systime() call. Only REGISTER_DERIVED is a
 * hardware PHC sample; SW_WALLCLOCK is the driver's wall-clock fallback (#545 tracks the I219 time source). A physical PHC claim of
 * the CMP_* and teardown final lines rests only on REGISTER_DERIVED samples; GET_CLOCK_CONFIG and GET_TIMESTAMP report no source */
typedef struct {
    BOOL ok;           /* STATUS_SUCCESS, full length, valid = 1 */
    LONG st;
    DWORD info;
    avb_u32 src;       /* AVB_PHC_SOURCE_*; UNKNOWN when the reply is not usable */
    avb_i32 rc;        /* get_systime_rc as returned */
    long long phc;
    LONGLONG q0, q1;   /* QPC ticks before the IOCTL and after it returned */
} HOLDCTL_HWREAD;

static void holdctl_hwread(HANDLE h, HOLDCTL_HWREAD *r)
{
    AVB_CROSS_TIMESTAMP_V2_REQUEST x;
    LARGE_INTEGER t;

    ZeroMemory(r, sizeof(*r));
    ZeroMemory(&x, sizeof(x));
    x.struct_version = AVB_XTSTAMP_V2_VERSION;
    x.struct_size = sizeof(x);
    r->src = AVB_PHC_SOURCE_UNKNOWN;
    QueryPerformanceCounter(&t);
    r->q0 = t.QuadPart;
    r->st = avb_ioctl_ntstatus(h, IOCTL_AVB_PHC_CROSSTIMESTAMP_V2, &x, sizeof(x), &x, sizeof(x), &r->info);
    QueryPerformanceCounter(&t);
    r->q1 = t.QuadPart;
    if (r->st == 0 && r->info == sizeof(x)) {
        r->src = x.avb_phc_source;
        r->rc = x.get_systime_rc;
        r->ok = (x.valid == 1);
        r->phc = (long long)x.phc_time_ns;
    }
}

static BOOL holdctl_hw(const HOLDCTL_HWREAD *r)
{
    return r->ok && r->src == AVB_PHC_SOURCE_REGISTER_DERIVED;
}

static const char *holdctl_src_name(const HOLDCTL_HWREAD *r)
{
    if (!r->ok) {
        return r->src == AVB_PHC_SOURCE_UNAVAILABLE ? "UNAVAILABLE" : "NOT READ";
    }
    switch (r->src) {
    case AVB_PHC_SOURCE_REGISTER_DERIVED: return "REGISTER_DERIVED";
    case AVB_PHC_SOURCE_SW_WALLCLOCK:     return "SW_WALLCLOCK";
    case AVB_PHC_SOURCE_UNAVAILABLE:      return "UNAVAILABLE";
    default:                              return "UNKNOWN";
    }
}

/* #505 r11: wall time between two V2 samples (QPC bracket centres, ns) and the half-width of that difference */
static double holdctl_hw_wall_ns(const HOLDCTL_HWREAD *a, const HOLDCTL_HWREAD *b, double *half_ns)
{
    LARGE_INTEGER f;

    QueryPerformanceFrequency(&f);
    if (half_ns != NULL) {
        *half_ns = ((double)(a->q1 - a->q0) + (double)(b->q1 - b->q0)) / 2.0 * 1e9 / (double)f.QuadPart;
    }
    return ((double)(b->q0 + b->q1) - (double)(a->q0 + a->q1)) / 2.0 * 1e9 / (double)f.QuadPart;
}

typedef struct {
    const char *label;
    HOLDCTL_HWREAD hw;   /* #505 r3: this anchor's V2 sample, taken after its other reads */
    BOOL valid;          /* a usable GET_CLOCK_CONFIG read exists */
    double mid_ns;       /* best GET_CLOCK_CONFIG bracket centre, ns since the first anchor's first read */
    double half_ns;      /* half its QPC bracket width */
    long long phc;       /* its PHC */
} HOLDCTL_DIAG_ANCHOR;

typedef struct {
    HOLDCTL_DIAG_ANCHOR a[HOLDCTL_DIAG_ANCHORS];
    int n;
    LONGLONG base, freq;
    INT64 pending_ns;    /* requested offsets of the steps that completed STATUS_SUCCESS since the previous anchor */
    int pending_steps;   /* steps (any outcome) since the previous anchor */
    int steps_total;     /* steps (any outcome) since the first anchor */
    INT64 total_ns;      /* requested offsets of every step that completed STATUS_SUCCESS since the first anchor */
    /* #505 2026-12-03: the pre-test rate, from the first FREE interval with no step before it (normally A0->A1). Evidence only:
     * no tolerance, oracle or verdict uses it */
    BOOL rate_ok;
    double rate, rate_unc;   /* (dPHC - dWall) / dWall and its bound from the two bracket half-widths */
} HOLDCTL_DIAG;

/* #505 2026-12-03: the snapshot registers observed at each anchor, time-bracketed (TRGTTIML0/H0 and TSAUXC). Correlation with a PHC
 * step is not a cause: these lines are evidence only and decide nothing */
static const struct { avb_u32 id; const char *name; } holdctl_diag_regs[] = {
    { AVB_HWREG_TRGTTIML0, "TRGTTIML0" }, { AVB_HWREG_TRGTTIMH0, "TRGTTIMH0" }, { AVB_HWREG_TSAUXC, "TSAUXC" },
};

static double holdctl_diag_ns(const HOLDCTL_DIAG *d, LONGLONG q)
{
    return (double)(q - d->base) * 1e9 / (double)d->freq;
}

/* Records that one PHC step happened since the previous anchor; its offset counts only when it completed STATUS_SUCCESS */
static void holdctl_diag_step(HOLDCTL_DIAG *d, INT64 offset_ns, BOOL ok)
{
    d->pending_steps++;
    d->steps_total++;
    if (ok) {
        d->pending_ns += offset_ns;
        d->total_ns += offset_ns;
    }
}

static void holdctl_diag_anchor(HOLDCTL_DIAG *d, HANDLE h, const AVB_ADAPTER_IDENTITY_REQUEST *id, const char *label)
{
    HOLDCTL_DIAG_READ cc[HOLDCTL_DIAG_READS], ts[HOLDCTL_DIAG_READS];
    LARGE_INTEGER t;
    int i, bc = -1, bt = -1;
    HOLDCTL_DIAG_ANCHOR *a;
    AVB_HW_SNAPSHOT_REQUEST snap;
    LONG sst;
    DWORD sinfo = 0;
    LONGLONG sq0, sq1;
    BOOL sok;
    const AVB_HWREG_ENTRY *tl = NULL, *th = NULL;

    if (d->n >= HOLDCTL_DIAG_ANCHORS) {
        printf("    [DIAG] anchor '%s' not taken: anchor table full\n", label);
        return;
    }
    if (d->n == 0) {
        LARGE_INTEGER f;
        QueryPerformanceFrequency(&f);
        d->freq = f.QuadPart;
        QueryPerformanceCounter(&t);
        d->base = t.QuadPart;
    }
    for (i = 0; i < HOLDCTL_DIAG_READS; i++) {
        AVB_CLOCK_CONFIG c;
        AVB_TIMESTAMP_REQUEST r;
        ZeroMemory(&c, sizeof(c));
        QueryPerformanceCounter(&t);
        cc[i].q0 = t.QuadPart;
        cc[i].st = avb_ioctl_ntstatus(h, IOCTL_AVB_GET_CLOCK_CONFIG, &c, sizeof(c), &c, sizeof(c), &cc[i].info);
        QueryPerformanceCounter(&t);
        cc[i].q1 = t.QuadPart;
        cc[i].status = c.status;
        cc[i].phc = (long long)c.systim;
        ZeroMemory(&r, sizeof(r));
        QueryPerformanceCounter(&t);
        ts[i].q0 = t.QuadPart;
        ts[i].st = avb_ioctl_ntstatus(h, IOCTL_AVB_GET_TIMESTAMP, &r, sizeof(r), &r, sizeof(r), &ts[i].info);
        QueryPerformanceCounter(&t);
        ts[i].q1 = t.QuadPart;
        ts[i].status = r.status;
        ts[i].phc = (long long)r.timestamp;
    }
    /* #505 2026-12-03: one snapshot after the PHC reads, bracketed by QPC; its reply is printed as returned */
    ZeroMemory(&snap, sizeof(snap));
    snap.version = AVB_HW_SNAPSHOT_VERSION;
    QueryPerformanceCounter(&t);
    sq0 = t.QuadPart;
    sst = avb_ioctl_ntstatus(h, IOCTL_AVB_QUERY_HW_SNAPSHOT, &snap, sizeof(snap), &snap, sizeof(snap), &sinfo);
    QueryPerformanceCounter(&t);
    sq1 = t.QuadPart;
    sok = sst == 0 && sinfo == sizeof(snap) && snap.status == 0 && snap.count == AVB_HWREG_COUNT;
    for (i = 0; i < HOLDCTL_DIAG_READS; i++) {
        BOOL okc = cc[i].st == 0 && cc[i].info == sizeof(AVB_CLOCK_CONFIG) && cc[i].status == 0;
        BOOL okt = ts[i].st == 0 && ts[i].info == sizeof(AVB_TIMESTAMP_REQUEST) && ts[i].status == 0;
        printf("    [DIAG] A%d '%s' did=0x%04X luid=0x%016llX CLOCK_CONFIG#%d qpc=[%.0f,%.0f]ns width=%.0fns phc=%lld st=0x%08lX info=%lu status=0x%X%s\n",
               d->n, label, id->device_id, id->net_luid, i, holdctl_diag_ns(d, cc[i].q0), holdctl_diag_ns(d, cc[i].q1),
               holdctl_diag_ns(d, cc[i].q1) - holdctl_diag_ns(d, cc[i].q0), cc[i].phc, (unsigned long)cc[i].st, (unsigned long)cc[i].info,
               cc[i].status, okc ? "" : " EXCLUDED");
        printf("    [DIAG] A%d '%s' did=0x%04X luid=0x%016llX TIMESTAMP#%d    qpc=[%.0f,%.0f]ns width=%.0fns phc=%lld st=0x%08lX info=%lu status=0x%X%s\n",
               d->n, label, id->device_id, id->net_luid, i, holdctl_diag_ns(d, ts[i].q0), holdctl_diag_ns(d, ts[i].q1),
               holdctl_diag_ns(d, ts[i].q1) - holdctl_diag_ns(d, ts[i].q0), ts[i].phc, (unsigned long)ts[i].st, (unsigned long)ts[i].info,
               ts[i].status, okt ? "" : " EXCLUDED");
        if (okc && (bc < 0 || (cc[i].q1 - cc[i].q0) < (cc[bc].q1 - cc[bc].q0))) {
            bc = i;
        }
        if (okt && (bt < 0 || (ts[i].q1 - ts[i].q0) < (ts[bt].q1 - ts[bt].q0))) {
            bt = i;
        }
    }
    a = &d->a[d->n];
    a->label = label;
    a->valid = (bc >= 0);
    if (a->valid) {
        a->mid_ns = (holdctl_diag_ns(d, cc[bc].q0) + holdctl_diag_ns(d, cc[bc].q1)) / 2.0;
        a->half_ns = (holdctl_diag_ns(d, cc[bc].q1) - holdctl_diag_ns(d, cc[bc].q0)) / 2.0;
        a->phc = cc[bc].phc;
        printf("    [DIAG] A%d '%s' best CLOCK_CONFIG#%d mid=%.0fns +-%.0fns phc=%lld\n", d->n, label, bc, a->mid_ns, a->half_ns, a->phc);
        if (bt >= 0) {
            double tmid = (holdctl_diag_ns(d, ts[bt].q0) + holdctl_diag_ns(d, ts[bt].q1)) / 2.0;
            double thalf = (holdctl_diag_ns(d, ts[bt].q1) - holdctl_diag_ns(d, ts[bt].q0)) / 2.0;
            /* the two paths are read one after the other: compare after removing the read-time difference */
            printf("    [DIAG] A%d '%s' TIMESTAMP#%d minus CLOCK_CONFIG#%d = %lld ns raw, %.0f ns after removing the %.0f ns read-time difference, "
                   "+-%.0f ns\n", d->n, label, bt, bc, ts[bt].phc - a->phc, (double)(ts[bt].phc - a->phc) - (tmid - a->mid_ns),
                   tmid - a->mid_ns, a->half_ns + thalf);
        } else {
            printf("    [DIAG] A%d '%s' no usable TIMESTAMP read: path comparison unmeasured\n", d->n, label);
        }
    } else {
        printf("    [DIAG] A%d '%s' no usable CLOCK_CONFIG read: this anchor is unmeasured\n", d->n, label);
    }
    printf("    [DIAG] A%d '%s' SNAPSHOT qpc=[%.0f,%.0f]ns width=%.0fns st=0x%08lX info=%lu status=0x%X count=%u%s\n", d->n, label,
           holdctl_diag_ns(d, sq0), holdctl_diag_ns(d, sq1), holdctl_diag_ns(d, sq1) - holdctl_diag_ns(d, sq0), (unsigned long)sst,
           (unsigned long)sinfo, snap.status, snap.count, sok ? "" : " EXCLUDED (no register value below is used)");
    for (i = 0; sok && i < (int)(sizeof(holdctl_diag_regs) / sizeof(holdctl_diag_regs[0])); i++) {
        const AVB_HWREG_ENTRY *e = NULL;
        unsigned k;
        for (k = 0; k < AVB_HWREG_COUNT; k++) {
            if (snap.entries[k].id == holdctl_diag_regs[i].id) {
                e = &snap.entries[k];
            }
        }
        if (e == NULL) {
            printf("    [DIAG] A%d '%s' %s id=%u: not in the reply\n", d->n, label, holdctl_diag_regs[i].name, holdctl_diag_regs[i].id);
            continue;
        }
        printf("    [DIAG] A%d '%s' %s id=%u offset=0x%05X value=0x%08X state=%u%s\n", d->n, label, holdctl_diag_regs[i].name, e->id, e->offset,
               e->value, e->state, e->state == AVB_HWREG_STATE_VALID ? "" : " (not VALID: value not used)");
        if (e->state == AVB_HWREG_STATE_VALID && e->id == AVB_HWREG_TRGTTIML0) { tl = e; }
        if (e->state == AVB_HWREG_STATE_VALID && e->id == AVB_HWREG_TRGTTIMH0) { th = e; }
    }
    if (tl != NULL && th != NULL && a->valid) {
        /* Read as seconds (H) and nanoseconds (L), the SYSTIM format of the PHC this anchor read; the snapshot is a separate read after it */
        long long target = (long long)th->value * NS_PER_SEC + (long long)tl->value;
        double smid = (holdctl_diag_ns(d, sq0) + holdctl_diag_ns(d, sq1)) / 2.0;
        printf("    [DIAG] A%d '%s' TRGTTIM0 %lld ns minus this anchor's PHC %lld = %lld ns; the snapshot was read %.0f ns +-%.0f ns after that "
               "PHC read (evidence only; correlation is not a cause)\n", d->n, label, target, a->phc, target - a->phc, smid - a->mid_ns,
               a->half_ns + (holdctl_diag_ns(d, sq1) - holdctl_diag_ns(d, sq0)) / 2.0);
    }
    holdctl_hwread(h, &a->hw);
    printf("    [DIAG] A%d '%s' V2 qpc=[%.0f,%.0f]ns st=0x%08lX info=%lu valid=%d source=%s rc=%d phc=%lld\n", d->n, label, holdctl_diag_ns(d, a->hw.q0),
           holdctl_diag_ns(d, a->hw.q1), (unsigned long)a->hw.st, (unsigned long)a->hw.info, a->hw.ok, holdctl_src_name(&a->hw), a->hw.rc, a->hw.phc);
    if (d->n > 0) {
        const HOLDCTL_DIAG_ANCHOR *p = &d->a[d->n - 1];
        if (p->valid && a->valid) {
            double dwall = a->mid_ns - p->mid_ns;
            double dphc = (double)(a->phc - p->phc);
            double resid = dphc - dwall - (double)d->pending_ns;
            printf("    [DIAG] interval A%d->A%d %s (%d step(s), counted offset %lld ns): dWall=%.0fns dPHC=%.0fns residual=%.0fns +-%.0fns "
                   "(%.1f ppm of dWall)\n", d->n - 1, d->n, d->pending_steps ? "STEP" : "FREE", d->pending_steps, (long long)d->pending_ns,
                   dwall, dphc, resid, p->half_ns + a->half_ns, dwall > 0 ? resid * 1e6 / dwall : 0.0);
            /* #505 2026-12-03: the pre-test rate is taken once, from a FREE interval with no step before it; later intervals are also
             * reported against it. Evidence only: the CLEANUP oracle and its 1 ms tolerance are unchanged */
            if (!d->rate_ok && d->steps_total == 0 && dwall > 0) {
                d->rate_ok = TRUE;
                d->rate = (dphc - dwall) / dwall;
                d->rate_unc = (p->half_ns + a->half_ns) / dwall;
                printf("    [DIAG] pre-test rate from A%d->A%d: %.1f ppm +-%.1f ppm (evidence only, no verdict)\n", d->n - 1, d->n, d->rate * 1e6,
                       d->rate_unc * 1e6);
            } else if (d->rate_ok) {
                printf("    [DIAG] interval A%d->A%d against the pre-test rate: residual=%.0fns +-%.0fns (evidence only, no verdict)\n", d->n - 1,
                       d->n, dphc - dwall * (1.0 + d->rate) - (double)d->pending_ns, p->half_ns + a->half_ns + d->rate_unc * dwall);
            }
        } else {
            printf("    [DIAG] interval A%d->A%d %s: unmeasured (an anchor has no usable read)\n", d->n - 1, d->n, d->pending_steps ? "STEP" : "FREE");
        }
    }
    d->pending_ns = 0;
    d->pending_steps = 0;
    d->n++;
}

/* #505 2026-12-03: first to last anchor, the completed steps (the compensation included) removed, raw and against the pre-test
 * rate. Evidence only: CLEANUP judges with its unchanged oracle and tolerance */
static void holdctl_diag_total(const HOLDCTL_DIAG *d)
{
    const HOLDCTL_DIAG_ANCHOR *f = &d->a[0], *l = &d->a[d->n > 0 ? d->n - 1 : 0];
    double dwall, dphc;

    if (d->n < 2 || !f->valid || !l->valid) {
        printf("    [DIAG] across the anchors: unmeasured (fewer than two anchors, or the first or last has no usable read)\n");
        return;
    }
    dwall = l->mid_ns - f->mid_ns;
    dphc = (double)(l->phc - f->phc);
    printf("    [DIAG] across the anchors A0->A%d (%d step(s), counted offset %lld ns): dWall=%.0fns dPHC=%.0fns residual=%.0fns +-%.0fns\n",
           d->n - 1, d->steps_total, (long long)d->total_ns, dwall, dphc, dphc - dwall - (double)d->total_ns, f->half_ns + l->half_ns);
    if (d->rate_ok) {
        printf("    [DIAG] across the anchors against the pre-test rate (%.1f ppm): residual=%.0fns +-%.0fns (evidence only; the CLEANUP verdict "
               "uses its unchanged 1 ms continuity oracle)\n", d->rate * 1e6, dphc - dwall * (1.0 + d->rate) - (double)d->total_ns,
               f->half_ns + l->half_ns + d->rate_unc * dwall);
    } else {
        printf("    [DIAG] across the anchors against the pre-test rate: not established (no FREE interval before the first step)\n");
    }
}

/* One synchronous PHC offset step on its own bound handle; returns TRUE when it completed STATUS_SUCCESS */
static BOOL holdctl_step(avb_u64 luid, INT64 ns, HOLDCTL_PHC_JOB *job)
{
    ZeroMemory(job, sizeof(*job));
    job->luid = luid;
    job->offset_ns = ns;
    (void)holdctl_phc_worker(job);
    printf("    [EVIDENCE] PHC_OFFSET_ADJUST %+lld ns: opened=%d ntstatus=0x%08lX status=0x%X %lu ms\n", (long long)ns, job->opened,
           (unsigned long)job->st, job->status, (unsigned long)job->ms);
    return job->opened && job->st == 0;
}

#define HOLDCTL_WORKER_MS   ((unsigned)AVB_PARAM_TASACT_HOLDCTL_WORKER_MS)   /* the held reseed: the driver holds at most 2000 ms */
#define HOLDCTL_SETTLE_MS   ((unsigned)AVB_PARAM_TASACT_HOLDCTL_SETTLE_MS)   /* further bounded wait for a reseed that has not completed by then */
#define HOLDCTL_ARM_TIMEOUT_MS ((unsigned)AVB_PARAM_TASACT_HOLDCTL_ARM_TIMEOUT_MS)   /* a hold-control case's own ARM: its arm_timeout_ms, longer than the case's steps */
#define HOLDCTL_HOLDING_MS  ((unsigned)AVB_PARAM_TASACT_HOLDCTL_HOLDING_MS)   /* bound for observing HOLDING after a case's held reseed was started */

/* TRUE while a PHC_OFFSET_ADJUST this test sent has not been observed to complete. A completion established here is collected: its
 * real result is printed and a completed step is added to *net_ns, so the cleanup compensates it */
static BOOL holdctl_outstanding(OWNED_WORKER *w, DWORD wait_ms, INT64 *net_ns)
{
    const HOLDCTL_PHC_JOB *job;

    if (w->state != OWNED_WORKER_RUNNING) {
        return FALSE;
    }
    if (owned_worker_wait(w, wait_ms) == OWNED_WORKER_RUNNING) {
        return TRUE;
    }
    job = (const HOLDCTL_PHC_JOB *)owned_worker_result(w);
    printf("    [EVIDENCE] late completion of the held PHC_OFFSET_ADJUST %+lld ns: opened=%d ntstatus=0x%08lX status=0x%X %lu ms\n",
           (long long)job->offset_ns, job->opened, (unsigned long)job->st, job->status, (unsigned long)job->ms);
    if (job->opened && job->st == 0) {
        *net_ns += job->offset_ns;
    }
    return FALSE;
}
#endif

/* ---- --metadata-events, TC-TASACT-META-002 and -003: ACTIVATE commits while a PHC reseed is held (#357 F1, #505 control) ---- */
#ifndef NDEBUG
#define META_RACE_ARM_MS      ((unsigned)AVB_PARAM_TASACT_META_RACE_ARM_MS)
#define META_RACE_HOLDING_MS  ((unsigned)AVB_PARAM_TASACT_META_RACE_HOLDING_MS)    /* bound for observing HOLDING after the reseed was started */
#define META_RACE_WORKER_MS   ((unsigned)AVB_PARAM_TASACT_META_RACE_WORKER_MS)   /* each operation: the driver holds at most 2000 ms */

typedef struct {
    HANDLE h;
    AVB_TAS_OP_REQUEST op;
    LONG st;
    DWORD information;
} META_RACE_ACT;

static DWORD WINAPI meta_race_activate(LPVOID p)
{
    META_RACE_ACT *a = (META_RACE_ACT *)p;

    a->st = avb_ioctl_ntstatus(a->h, IOCTL_AVB_TAS_ACTIVATE, &a->op, sizeof(a->op), &a->op, sizeof(a->op), &a->information);
    CloseHandle(a->h);
    return 0;
}
#endif

/** The race was not started: every line of the case is INCONCLUSIVE with the reason, never PASS */
static void meta_race_not_run(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, BOOL back, const char *reason)
{
    verdict("INCONCLUSIVE", "WINDOW", index, id->device_id, reason);
    verdict("INCONCLUSIVE", "GENERATION", index, id->device_id, reason);
    verdict("INCONCLUSIVE", "STATUS_OFFSET", index, id->device_id, reason);
    if (back) {
        verdict("INCONCLUSIVE", "NEW_PHC", index, id->device_id, reason);
    }
}

/** h: bound control and query handle; ha: bound handle of the ACTIVATE, closed here. Every mutation is undone by the caller's
 *  owned NIC cycle. Each line is its own measurement; what was not established is INCONCLUSIVE, never PASS. back: META-003 */
static void run_meta_race(HANDLE h, HANDLE ha, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame, BOOL back)
{
#ifdef NDEBUG
    (void)h; (void)frame;
    CloseHandle(ha);
    meta_race_not_run(index, id, back, "Release build: the #505 hold control is Debug-only, not exercised (never PASS)");
#else
    IOCTL_VERSION ver = {0};
    AVB_DEBUG_PHC_HOLD_REQUEST armed, r, d;
    HOLDCTL_PHC_JOB job, reseed;
    META_RACE_ACT act, done;
    OWNED_OP *wp, *wa;   /* registered: cleanup_and_verify waits for them itself and never judges a final state while one is open */
    QUERY_READ q0, q1, qb, qs;
    AVB_OFFSET_REQUEST off;
    DWORD br = 0, info = 0, t0;
    LONG st, stq;
    const INT64 step_ns = back ? -(INT64)META_BACK_NS : (INT64)META_OFFSET_NS;
    const long long status_step = back ? -META_STATUS_STEP_NS : META_STATUS_STEP_NS;
    long long w0, w1, w2, w3;
    BOOL stepped;
    long long phc = 0, phc_after = 0, base;
    BOOL holding = FALSE, sent = FALSE, held, settled, real, phc_read;
    TAS_RACE_MARKERS m;
    TAS_RACE_ORDER order;
    unsigned polls = 0;
    char why[700];

    wp = owned_op_new(&g_ops, id->net_luid);
    wa = owned_op_new(&g_ops, id->net_luid);
    if (wp == NULL || wa == NULL) {
        CloseHandle(ha);
        meta_race_not_run(index, id, back, "no memory to own the operations of the race: not started");
        return;
    }
    if (!DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &ver, sizeof(ver), &ver, sizeof(ver), &br, NULL) || br < sizeof(ver) ||
        !(ver.Flags & AVB_VERSION_FLAG_DEBUG_BUILD)) {
        CloseHandle(ha);
        meta_race_not_run(index, id, back, "no Debug driver (GET_VERSION): the hold control is not served, not exercised (never PASS)");
        return;
    }
    query(h, &q0);
    print_query("before the race", &q0);
    if (!query_valid(&q0) || q0.q.generation == 0 || q0.q.context_epoch == 0 || !read_phc(h, &phc)) {
        CloseHandle(ha);
        meta_race_not_run(index, id, back, "no valid non-zero generation/epoch pair or no PHC: the race request cannot be built");
        return;
    }
    /* BaseT leaves the whole hold plus the usual lead, so an ACTIVATE that has to wait for the reseed still has its margin */
    base = (phc + BASE_LEAD_NS + (long long)META_RACE_HOLD_MS * NS_PER_MS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS;
    if (back) {   /* META-003: the last cycle boundary the old PHC has passed; seconds ahead once the PHC is stepped back */
        base = phc / CYCLE_NS * CYCLE_NS;
        if (phc < 2 * (long long)META_BACK_NS) {
            CloseHandle(ha);
            meta_race_not_run(index, id, back, "the PHC is too small to be stepped back by the test's 5 s: not exercised");
            return;
        }
    }
    ZeroMemory(&act, sizeof(act));
    act.h = ha;
    act.st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    build_op(&act.op, id->net_luid, &q0.q, base, frame);
    act.op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
    done = act;
    st = holdctl(h, AVB_DEBUG_PHC_HOLD_ARM, META_RACE_HOLD_MS, META_RACE_ARM_MS, &armed, &info);
    holdctl_print("ARM", st, info, &armed);
    if (st != 0 || armed.state != AVB_DEBUG_PHC_HOLD_ARMED || armed.arm_id == 0) {
        CloseHandle(ha);
        sprintf_s(why, sizeof(why), "ARM completed 0x%08lX: the reseed cannot be held, the race was not started", (unsigned long)st);
        meta_race_not_run(index, id, back, why);
        return;
    }
    ZeroMemory(&job, sizeof(job));
    ZeroMemory(&reseed, sizeof(reseed));
    job.luid = id->net_luid;
    job.offset_ns = step_ns;
    reseed.st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    t0 = GetTickCount();
    held = owned_worker_start(&wp->worker, holdctl_phc_worker, &job, sizeof(job));
    while (held && !holding && GetTickCount() - t0 < META_RACE_HOLDING_MS) {
        stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
        polls++;
        holding = stq == 0 && r.arm_id == armed.arm_id && r.state == AVB_DEBUG_PHC_HOLD_HOLDING;
        if (!holding) { Sleep(1); }
    }
    if (holding) {
        sent = owned_worker_start(&wa->worker, meta_race_activate, &act, sizeof(act));   /* arrives while the reseed is held */
    }
    if (!sent) {
        CloseHandle(ha);
    }
    (void)holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);   /* an unused arm only; no-op while HOLDING */
    (void)owned_worker_wait(&wa->worker, META_RACE_WORKER_MS);
    (void)owned_worker_wait(&wp->worker, META_RACE_WORKER_MS);
    settled = wp->worker.state != OWNED_WORKER_RUNNING && wa->worker.state != OWNED_WORKER_RUNNING;
    if (wp->worker.state == OWNED_WORKER_DONE) { reseed = *(const HOLDCTL_PHC_JOB *)owned_worker_result(&wp->worker); }
    if (wa->worker.state == OWNED_WORKER_DONE) { done = *(const META_RACE_ACT *)owned_worker_result(&wa->worker); }
    printf("    [EVIDENCE] HOLDING observed=%d after %u polls; PHC_OFFSET_ADJUST %+lld ns: started=%d ended=%d ntstatus=0x%08lX status=0x%X "
           "%lu ms; ACTIVATE op=0x%016llX gen=%llu epoch=%llu base=%lld (PHC %lld): sent=%d ended=%d ntstatus=0x%08lX information=%lu\n",
           holding, polls, (long long)step_ns, held, wp->worker.state == OWNED_WORKER_DONE, (unsigned long)reseed.st, reseed.status,
           (unsigned long)reseed.ms, act.op.client_op_id, act.op.expected_generation, act.op.context_epoch, base, phc, sent,
           wa->worker.state == OWNED_WORKER_DONE, (unsigned long)done.st, (unsigned long)done.information);
    stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
    holdctl_print("QUERY after the race", stq, info, &r);
    query(h, &q1);
    print_query("after the race", &q1);

    phc_read = read_phc(h, &phc_after);

    /* Both operations are this test's own and really took effect; the order then comes from the markers alone */
    real = settled && sent && stq == 0 && r.arm_id == armed.arm_id && r.net_luid == id->net_luid && r.context_epoch == q0.q.context_epoch &&
           r.state == AVB_DEBUG_PHC_HOLD_RELEASED && r.phc_source == AVB_DEBUG_PHC_HOLD_SRC_PHC_OFFSET_ADJUST && reseed.opened &&
           reseed.st == 0 && r.phc_rc == 0 && r.activate_op_id == act.op.client_op_id && r.activate_result == AVB_TAS_ACT_COMMITTED &&
           done.st == 0 && done.information == (DWORD)sizeof(done.op);
    m.hold_begin = r.hold_begin_seq;
    m.hold_end = r.hold_end_seq;
    m.arrival = r.activate_arrival_seq;
    m.commit = r.activate_commit_seq;
    m.write_enter = r.phc_write_enter_seq;
    m.write_done = r.phc_write_done_seq;
    order = real ? tas_race_order(&m) : TAS_RACE_NOT_ESTABLISHED;
    sprintf_s(why, sizeof(why), "markers: hold %llu..%llu, ACTIVATE arrival %llu, commit %llu, PHC write %llu..%llu; reseed 0x%08lX rc %d, ACTIVATE "
              "0x%08lX result %u, operations ended %d: %s", m.hold_begin, m.hold_end, m.arrival, m.commit, m.write_enter, m.write_done,
              (unsigned long)reseed.st, r.phc_rc, (unsigned long)done.st, r.activate_result, settled,
              order == TAS_RACE_COMMIT_FIRST ? "the commit precedes the held PHC write" :
              (order == TAS_RACE_WRITE_FIRST ? "the held PHC write precedes the commit" : "no order of both operations established (not judged)"));
    verdict(order != TAS_RACE_NOT_ESTABLISHED ? "PASS" : "INCONCLUSIVE", "WINDOW", index, id->device_id, why);
    if (order == TAS_RACE_NOT_ESTABLISHED) {
        sprintf_s(why, sizeof(why), "no established order (see WINDOW): the required step is unknown (generation %llu -> %llu printed)",
                  q0.q.generation, q1.q.generation);
        verdict("INCONCLUSIVE", "GENERATION", index, id->device_id, why);
    } else {
        meta_line("GENERATION", index, id->device_id, &q0, &q1, tas_race_required_step(order), order == TAS_RACE_COMMIT_FIRST ?
                  "commit, then the held PHC reseed on the retained schedule (L7 +1, L10 +1)" : "PHC reseed on the CLEAN record, then the commit (L7 +1)");
    }
    if (back) {
        const TAS_RACE_PHC used = phc_read ? tas_race_phc_used(order, base, phc, phc_after) : TAS_RACE_PHC_NOT_SHOWN;
        sprintf_s(why, sizeof(why), "BaseT %lld, old PHC %lld (BaseT passed on it), PHC after the step %s%lld: %s", base, phc, phc_read ? "" : "unread ",
                  phc_after, used == TAS_RACE_PHC_NEW ? "committed after the PHC write, so judged by the new PHC" :
                  (used == TAS_RACE_PHC_PASSED_BASE ? "committed before the PHC write although BaseT had passed" :
                  "the ACTIVATE did not commit after the PHC write: which PHC it was judged by is not shown"));
        verdict(used == TAS_RACE_PHC_NEW ? "PASS" : (used == TAS_RACE_PHC_PASSED_BASE ? "FAIL" : "INCONCLUSIVE"), "NEW_PHC", index, id->device_id, why);
    }
    if (settled) {
        verdict("PASS", "SETTLED", index, id->device_id, "the PHC reseed and the ACTIVATE ended within their bounds");
    } else {
        verdict("INCONCLUSIVE", "SETTLED", index, id->device_id, "the PHC reseed or the ACTIVATE did not end within its bound: the race is not judged, "
                "and the cleanup decides whether a final state can be established");
    }

    /* STATUS_OFFSET: a measurable PHC_OFFSET_ADJUST (the one-shot hold is spent) on the commit of this case, which no event has hit yet */
    if (order != TAS_RACE_WRITE_FIRST) {
        verdict("INCONCLUSIVE", "STATUS_OFFSET", index, id->device_id, "no commit of this case that the held reseed did not hit (see WINDOW): the step is not sent");
    } else {
        w0 = wall_now_ns();
        query(h, &qb);
        w1 = wall_now_ns();
        ZeroMemory(&off, sizeof(off));
        off.offset_ns = status_step;
        info = 0;
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_PHC_OFFSET_ADJUST, &off, sizeof(off), &off, sizeof(off), &info);
        w2 = wall_now_ns();
        query(h, &qs);
        w3 = wall_now_ns();
        print_query("before the status step", &qb);
        print_query("after the status step", &qs);
        stepped = tas_phc_step(status_step, query_valid(&qb), &qb.q, query_valid(&qs), &qs.q, w2 - w1, w3 - w0);
        printf("    [EVIDENCE] STATUS_OFFSET: PHC_OFFSET_ADJUST %+lld ns: ntstatus=0x%08lX information=%lu status=0x%X; PHC %llu -> %llu over %lld to "
               "%lld ns of wall time: the step is %s\n", status_step, (unsigned long)st, info, off.status, qb.q.phc_after_ns,
               qs.q.phc_before_ns, w2 - w1, w3 - w0, stepped ? "measured" : "NOT measured");
        meta_reseed_status("STATUS_OFFSET", index, id->device_id, &qb, &qs, &act.op, st == 0 && stepped,
                           back ? "PHC_OFFSET_ADJUST -100 ms" : "PHC_OFFSET_ADJUST +100 ms");
    }
#endif
}

/* ---- --metadata-events, TC-TASACT-META-004: a FilterRestart with a retained schedule (#357, #352 R1 L10; trigger and lookup of #364) ---- */
#define META_RESTART_LIST_BYTES  16384
#define META_RESTART_NAME_CHARS  160
#define META_RESTART_QUIET_MS    ((unsigned)AVB_PARAM_TASACT_META_RESTART_QUIET_MS)   /* looking for a moment in the open window with no outstanding send; then it is sent anyway */
#define META_RESTART_BOUND_MS    ((unsigned)AVB_PARAM_TASACT_META_RESTART_BOUND_MS)   /* Pause and Restart entered; then hw_read READ again: a stop condition, no criterion */
#define META_RESTART_IOCTL_MS    ((unsigned)AVB_PARAM_TASACT_META_RESTART_IOCTL_MS)    /* the trigger only schedules, so it returns at once (#364) */
#define META_STALE_ARM_MS        ((unsigned)AVB_PARAM_TASACT_META_STALE_ARM_MS)

typedef struct {
    avb_u64 luid;
    WCHAR name[META_RESTART_NAME_CHARS];
    USHORT bytes;
    BOOL opened;
    LONG st;
    DWORD information;
} META_RESTART_JOB;

static DWORD WINAPI meta_restart_worker(LPVOID p)
{
    META_RESTART_JOB *job = (META_RESTART_JOB *)p;
    HANDLE h = open_bound(GENERIC_READ | GENERIC_WRITE, job->luid);

    job->st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    job->opened = h != INVALID_HANDLE_VALUE;
    if (job->opened) {
        job->st = avb_ioctl_ntstatus(h, IOCTL_FILTER_RESTART_ONE_INSTANCE, job->name, job->bytes, NULL, 0, &job->information);
        CloseHandle(h);
    }
    return 0;
}

/** The one filter instance that carries this adapter's interface GUID (#364); every instance is printed */
static TAS_INSTANCE_RESULT meta_find_instance(HANDLE h, avb_u64 luid, META_RESTART_JOB *job)
{
    static BYTE list[META_RESTART_LIST_BYTES];
    const WCHAR *name = NULL;
    WCHAR guid[40];
    NET_LUID l;
    GUID g;
    USHORT bytes = 0, n;
    DWORD br = 0, at;
    TAS_INSTANCE_RESULT r;

    l.Value = luid;
    if (ConvertInterfaceLuidToGuid(&l, &g) != NO_ERROR) {
        return TAS_INSTANCE_NONE;
    }
    swprintf_s(guid, 40, L"{%08lX-%04X-%04X-%02X%02X-%02X%02X%02X%02X%02X%02X}", g.Data1, g.Data2, g.Data3, g.Data4[0], g.Data4[1], g.Data4[2],
               g.Data4[3], g.Data4[4], g.Data4[5], g.Data4[6], g.Data4[7]);
    if (!DeviceIoControl(h, IOCTL_FILTER_ENUERATE_ALL_INSTANCES, NULL, 0, list, sizeof(list), &br, NULL)) {
        printf("    [EVIDENCE] filter instance list unreadable (error %lu)\n", GetLastError());
        return TAS_INSTANCE_MALFORMED;
    }
    for (at = 0; at + sizeof(USHORT) <= br; at += n) {
        memcpy(&n, list + at, sizeof(n));
        at += sizeof(USHORT);
        if (n > br - at) {
            break;
        }
        printf("    [EVIDENCE] filter instance %.*ls\n", (int)(n / sizeof(WCHAR)), (const WCHAR *)(list + at));
    }
    r = tas_instance_find(list, br, guid, &name, &bytes);
    if (r == TAS_INSTANCE_FOUND && bytes > sizeof(job->name)) {
        r = TAS_INSTANCE_MALFORMED;
    }
    if (r == TAS_INSTANCE_FOUND) {
        memcpy(job->name, name, bytes);
        job->bytes = bytes;
    }
    printf("    [EVIDENCE] adapter GUID %ls: lookup %d (0 = exactly one instance), %u bytes\n", guid, r, bytes);
    return r;
}

/** Two successive PHC reads: a running clock rises between them */
static void meta_phc_reads(HANDLE h, const char *label, TAS_PHC_READS *r)
{
    ZeroMemory(r, sizeof(*r));
    r->read = read_phc(h, &r->phc[0]);
    Sleep(2);
    r->read = read_phc(h, &r->phc[1]) && r->read;
    printf("    [EVIDENCE] PHC %s: read=%d %lld, %lld\n", label, r->read, r->phc[0], r->phc[1]);
}

static BOOL meta_same_context(const QUERY_READ *a, const QUERY_READ *b)
{
    return query_valid(a) && query_valid(b) && a->q.context_epoch != 0 && a->q.context_epoch == b->q.context_epoch;
}

/** h: control and measurement; h2: the second bound instance, closed here. Returns the epoch of the context the case ran in, 0 when none was
 *  measured. Every state change is undone by the caller's owned NIC cycle */
static avb_u64 run_meta_restart(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame)
{
    AVB_TAS_OP_REQUEST op;
    AVB_TAS_STATE s;
    AVB_HW_STATE_QUERY hw;
    AVB_DEVICE_INFO_REQUEST init;
    AVB_DRIVER_STATISTICS before, now;
    TAS_LIFECYCLE_EVIDENCE le;
    TAS_LIFECYCLE_OUTCOME outcome = TAS_LIFECYCLE_NOT_TRIGGERED;
    META_RESTART_JOB job, *done;
    TAS_PHC_READS p0, p1;
    TAS_PHC_RESET reset;
    QUERY_READ q0, qa, qi, qt, qe, qx, qy;
    OWNED_OP *trigger;
    DWORD information = 0, br = 0, t0;
    LONG st;
    long long phc = 0, base;
    BOOL record, retained, quiet = FALSE, entered, completed, event, readable = FALSE;
    AVB_DRIVER_STATISTICS sp, sz;
    BOOL read_sp = FALSE, read_sz = FALSE, paused, status_quiet;
    TAS_EV_OUT ctl, pause_out, rec;
    TAS_EV_COUNT cnt;
    TAS_RESTART_STAGE stage;
    unsigned polls;
    char why[700];

    /* COMMIT: the retained schedule, its epoch and its generation, measured */
    query(h, &q0);
    print_query("before the commit", &q0);
    retained = FALSE;
    ZeroMemory(&s, sizeof(s));
    ZeroMemory(&op, sizeof(op));
    st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    if (query_valid(&q0) && read_phc(h, &phc)) {
        base = (phc + BASE_LEAD_NS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS;
        build_op(&op, id->net_luid, &q0.q, base, frame);
        op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
        st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE, &op, sizeof(op), &op, sizeof(op), &information);
    } else {
        base = 0;
    }
    record = read_state(h, &s);
    query(h, &qa);
    print_query("after the commit", &qa);
    retained = st == 0 && information == (DWORD)sizeof(op) && record && s.armed == AVB_TAS_STATE_ARMED && meta_same_context(&q0, &qa) &&
               qa.q.generation != 0;
    sprintf_s(why, sizeof(why), "ACTIVATE op=0x%016llX base=%lld ntstatus=0x%08lX information=%lu, record %s%d, pair epoch %llu generation %llu -> %llu",
              op.client_op_id, base, (unsigned long)st, (unsigned long)information, record ? "" : "unread ", record ? (int)s.armed : -1,
              qa.q.context_epoch, q0.q.generation, qa.q.generation);
    verdict(retained ? "PASS" : "FAIL", "COMMIT", index, id->device_id, why);
    if (!retained) {
        static const char *const lines[] = { "INIT_READY", "CONTROL_BEFORE", "RESTART", "RESEED", "GENERATION", "STATUS_RESTART", "RECORD_RESTART",
                                             "ONCE", "STALE_VIEW" };
        unsigned k;

        for (k = 0; k < sizeof(lines) / sizeof(lines[0]); k++) {
            verdict("BLOCKED", lines[k], index, id->device_id, "no retained schedule (see COMMIT): no restart is triggered and nothing can be judged");
        }
        CloseHandle(h2);
        return query_valid(&qa) ? qa.q.context_epoch : 0;
    }

    /* INIT_READY: the second instance's INIT_DEVICE on a READY adapter is no invalidating event */
    ZeroMemory(&hw, sizeof(hw));
    if (!DeviceIoControl(h2, IOCTL_AVB_GET_HW_STATE, &hw, sizeof(hw), &hw, sizeof(hw), &br, NULL)) {
        hw.hw_state = (avb_u32)AVB_HW_UNBOUND;
    }
    meta_phc_reads(h, "before INIT_DEVICE", &p0);
    ZeroMemory(&init, sizeof(init));
    information = 0;
    st = avb_ioctl_ntstatus(h2, IOCTL_AVB_INIT_DEVICE, &init, sizeof(init), &init, sizeof(init), &information);
    meta_phc_reads(h, "after INIT_DEVICE", &p1);
    query(h, &qi);
    printf("    [EVIDENCE] INIT_DEVICE on the second bound instance: hw_state=%u (READY is %u) ntstatus=0x%08lX generation %llu -> %llu\n", hw.hw_state,
           (unsigned)AVB_HW_PTP_READY, (unsigned long)st, qa.q.generation, qi.q.generation);
    reset = tas_phc_reset(&p0, &p1);
    if (!tas_init_control(hw.hw_state == (avb_u32)AVB_HW_PTP_READY, st == 0, reset)) {
        sprintf_s(why, sizeof(why), "not the control this line needs: hw_state %u, INIT_DEVICE 0x%08lX, PHC %s (generation %llu -> %llu printed)", hw.hw_state,
                  (unsigned long)st, reset == TAS_PHC_RESET_SHOWN ? "was reset" : (reset == TAS_PHC_RESET_NOT_SHOWN ? "ran on without a reset" :
                  "not measured running before and after"), qa.q.generation, qi.q.generation);
        verdict("INCONCLUSIVE", "INIT_READY", index, id->device_id, why);
    } else {
        meta_line("INIT_READY", index, id->device_id, &qa, &qi, 0, "INIT_DEVICE on a second instance of the READY adapter, schedule retained");
    }
    CloseHandle(h2);

    /* The trigger: after BaseT, in the open window, with no outstanding send when that can be observed within the bound */
    t0 = GetTickCount();
    for (polls = 0; !quiet && GetTickCount() - t0 < META_RESTART_QUIET_MS; polls++) {
        quiet = read_phc(h, &phc) && phc > base + CYCLE_NS && phc % CYCLE_NS > WINDOW_START_NS + (WINDOW_END_NS - WINDOW_START_NS) / 4 &&
                phc % CYCLE_NS < WINDOW_END_NS - (WINDOW_END_NS - WINDOW_START_NS) / 4 && read_stats(h, &before) && before.OutstandingSendNBLs == 0;
        if (!quiet) { Sleep(5); }
    }
    ZeroMemory(&job, sizeof(job));
    job.luid = id->net_luid;
    trigger = owned_op_new(&g_ops, id->net_luid);
    read_sp = read_stats(h, &sp);   /* before the control: a status indication from here on is counted (STATUS_RESTART) */
    query(h, &qt);
    print_query("before the restart", &qt);
    ctl = meta_same_context(&qa, &qt) && qt.q.generation == qa.q.generation ? tas_ev_control_retained(TRUE, &qt.q) : TAS_EV_INCONCLUSIVE;
    sprintf_s(why, sizeof(why), "this commit before the Pause: current %u/0x%X next %u/0x%X commit %u snapshot 0x%X, epoch %llu generation %llu "
              "(after the commit %llu, %llu): %s", qt.q.current_status, qt.q.current_reasons, qt.q.next_status, qt.q.next_reasons,
              qt.q.current_commit.state, qt.q.snapshot_reasons, qt.q.context_epoch, qt.q.generation, qa.q.context_epoch, qa.q.generation,
              ctl == TAS_EV_PASS ? "RETAINED without a snapshot reason: the positive control" :
              "no positive control in this commit's context: STATUS_RESTART judges nothing");
    verdict(ctl == TAS_EV_PASS ? "PASS" : "INCONCLUSIVE", "CONTROL_BEFORE", index, id->device_id, why);
    meta_phc_reads(h, "before the restart", &p0);
    if (trigger == NULL || meta_find_instance(h, id->net_luid, &job) != TAS_INSTANCE_FOUND || !read_stats(h, &before)) {
        static const char *const lines[] = { "RESTART", "RESEED", "GENERATION", "STATUS_RESTART", "RECORD_RESTART", "ONCE", "STALE_VIEW" };
        unsigned k;

        for (k = 0; k < sizeof(lines) / sizeof(lines[0]); k++) {
            verdict("INCONCLUSIVE", lines[k], index, id->device_id, "the restart was not triggered: no single filter instance, no statistics or no memory");
        }
        return qa.q.context_epoch;
    }
    printf("    [EVIDENCE] trigger: PHC %lld (BaseT %lld), quiet moment %d after %u polls, outstanding sends %llu, pause=%llu restart=%llu gen=%llu attach=%llu "
           "detach=%llu\n", phc, base, quiet, polls, before.OutstandingSendNBLs, before.FilterPauseCount, before.FilterRestartCount,
           before.PauseRestartGeneration, before.FilterAttachCount, before.FilterDetachCount);
    trigger->effect_open = TRUE;   /* it only schedules: its returning settles nothing */
    if (!owned_worker_start(&trigger->worker, meta_restart_worker, &job, sizeof(job))) {
        trigger->effect_open = FALSE;
    }
    (void)owned_worker_wait(&trigger->worker, META_RESTART_IOCTL_MS);
    done = (META_RESTART_JOB *)owned_worker_result(&trigger->worker);
    printf("    [EVIDENCE] IOCTL_FILTER_RESTART_ONE_INSTANCE: returned=%d opened=%d ntstatus=0x%08lX information=%lu (no evidence of a restart)\n", done != NULL,
           done != NULL && done->opened, (unsigned long)(done != NULL ? done->st : (LONG)AVB_NTSTATUS_UNAVAILABLE), (unsigned long)(done != NULL ? done->information : 0));
    if (done != NULL && (!done->opened || !NT_SUCCESS(done->st))) {
        trigger->effect_open = FALSE;   /* it was not sent, or it was refused: nothing was scheduled */
    }

    /* RESTART: counters and epoch; then the end of the event */
    t0 = GetTickCount();
    ZeroMemory(&le, sizeof(le));
    now = before;
    while (GetTickCount() - t0 < META_RESTART_BOUND_MS) {
        if (read_stats(h, &now)) {
            tas_lifecycle_evidence(&before, &now, FALSE, &le);
            outcome = tas_lifecycle_outcome(&le);
            if (outcome != TAS_LIFECYCLE_NOT_TRIGGERED && outcome != TAS_LIFECYCLE_PAUSE_ONLY) {
                break;
            }
        }
        Sleep(20);
    }
    printf("    [EVIDENCE] after %lu ms: outcome %d pause%+lld restart%+lld gen%+lld attach%+lld detach%+lld outstanding sends %llu\n",
           (unsigned long)(GetTickCount() - t0), outcome, le.pause_delta, le.restart_delta, le.generation_delta, le.attach_delta, le.detach_delta,
           now.OutstandingSendNBLs);
    entered = outcome == TAS_LIFECYCLE_RESTART_ENTERED;   /* seen before any query that could show the end */
    t0 = GetTickCount();
    do {
        query(h, &qe);
        readable = query_readable(&qe);
        if (!readable) { Sleep(50); }
    } while (entered && !readable && GetTickCount() - t0 < META_RESTART_BOUND_MS);
    meta_phc_reads(h, "after the restart", &p1);
    query(h, &qe);
    readable = query_readable(&qe);   /* the judged query; it shows the end only after the Restart entry was seen (tas_restart_stage) */
    print_query("after the restart", &qe);
    if (read_stats(h, &now)) {
        tas_lifecycle_evidence(&before, &now, FALSE, &le);   /* after the judged query: a pause that began since then is not missed */
        outcome = tas_lifecycle_outcome(&le);
    } else {
        outcome = TAS_LIFECYCLE_NOT_TRIGGERED;   /* not measured after the query: nothing is established */
    }
    stage = tas_restart_stage(entered, outcome == TAS_LIFECYCLE_RESTART_ENTERED, meta_same_context(&qt, &qe), readable);
    completed = stage == TAS_RESTART_COMPLETED;
    if (completed) {
        trigger->effect_open = FALSE;   /* only a shown end closes it: the entry counters move before the bring-up */
    }
    sprintf_s(why, sizeof(why), "pause%+lld restart%+lld gen%+lld attach%+lld detach%+lld, epoch %llu -> %llu, bring-up %s: %s", le.pause_delta, le.restart_delta,
              le.generation_delta, le.attach_delta, le.detach_delta, qt.q.context_epoch, qe.q.context_epoch,
              completed ? "completed (hw_read READ)" : "completion not shown within the bound",
              completed ? "one restart in the same context" :
              (stage == TAS_RESTART_ENTERED ? "entered in the same context, its end is not shown: it may still write and stays an open operation" :
               "one restart in the same context is not established"));
    verdict(completed ? "PASS" : "INCONCLUSIVE", "RESTART", index, id->device_id, why);
    reset = tas_phc_reset(&p0, &p1);
    sprintf_s(why, sizeof(why), "PHC %lld, %lld before, %lld, %lld after: %s", p0.phc[0], p0.phc[1], p1.phc[0], p1.phc[1],
              reset == TAS_PHC_RESET_SHOWN ? "the clock went below its last value and runs: reset" :
              (reset == TAS_PHC_RESET_NOT_SHOWN ? "no reset shown (it advanced; continuity is not judged)" : "not measured"));
    verdict(reset == TAS_PHC_RESET_SHOWN ? "PASS" : "INCONCLUSIVE", "RESEED", index, id->device_id, why);
    event = completed && reset == TAS_PHC_RESET_SHOWN;
    if (event) {
        meta_line("GENERATION", index, id->device_id, &qt, &qe, 1, "one FilterRestart that reset the PHC under a retained schedule (L10)");
    } else {
        sprintf_s(why, sizeof(why), "the invalidating event is not established (see RESTART and RESEED): no step is required (generation %llu -> %llu printed)",
                  qt.q.generation, qe.q.generation);
        verdict("INCONCLUSIVE", "GENERATION", index, id->device_id, why);
    }
    /* STATUS_RESTART: the Pause class (#365 B). The reply after the completed Restart and two further ones: its return ends nothing */
    query(h, &qx);
    query(h, &qy);
    read_sz = read_stats(h, &sz);   /* after the last judged reply */
    printf("    [EVIDENCE] two further queries: generation %llu, %llu\n", qx.q.generation, qy.q.generation);
    ZeroMemory(&cnt, sizeof(cnt));
    tas_ev_count(&cnt, tas_ev_unreconciled(query_valid(&qe), &qe.q));
    tas_ev_count(&cnt, tas_ev_unreconciled(query_valid(&qx), &qx.q));
    tas_ev_count(&cnt, tas_ev_unreconciled(query_valid(&qy), &qy.q));
    paused = ctl == TAS_EV_PASS && completed && meta_same_context(&qe, &qy) && qe.q.context_epoch == qt.q.context_epoch;
    status_quiet = read_sp && read_sz && sp.FilterStatusCount == sz.FilterStatusCount;
    pause_out = tas_ev_pause_phase(&cnt, paused, status_quiet);
    printf("    [EVIDENCE] STATUS_RESTART: replies %s, %s, %s; from before the control to after the last reply: statistics %s, FilterStatus %+lld, "
           "NetPnP %+lld, pause %+lld, restart %+lld (evidence of this context's counters only)\n", tas_ev_class(&qe.q), tas_ev_class(&qx.q),
           tas_ev_class(&qy.q), read_sp && read_sz ? "read" : "NOT read",
           read_sp && read_sz ? (long long)(sz.FilterStatusCount - sp.FilterStatusCount) : 0LL,
           read_sp && read_sz ? (long long)(sz.FilterNetPnPCount - sp.FilterNetPnPCount) : 0LL,
           read_sp && read_sz ? (long long)(sz.FilterPauseCount - sp.FilterPauseCount) : 0LL,
           read_sp && read_sz ? (long long)(sz.FilterRestartCount - sp.FilterRestartCount) : 0LL);
    sprintf_s(why, sizeof(why), "required after the Pause: S1 UNKNOWN/UNKNOWN, reasons 0, EVENT_UNRECONCILED in each of 3 replies: %u as required, "
              "%u not, %u missing; first current %u/0x%X next %u/0x%X commit %u snapshot 0x%X, last current %u/0x%X snapshot 0x%X: %s",
              cnt.pass, cnt.fail, cnt.missing, qe.q.current_status, qe.q.current_reasons, qe.q.next_status, qe.q.next_reasons,
              qe.q.current_commit.state, qe.q.snapshot_reasons, qy.q.current_status, qy.q.current_reasons, qy.q.snapshot_reasons,
              !paused ? "no Pause after a positive control with its Restart completed in this context (see CONTROL_BEFORE, RESTART): not judged" :
              (pause_out == TAS_EV_FAIL ? "a reply without the answer: the Pause did not invalidate the retained commit" :
              (!status_quiet ? "FilterStatus entered on this context or not read: a link indication gives the same answer, the Pause is not separated" :
              (pause_out == TAS_EV_PASS ? "no status indication on this context: the answer is the Pause's" : "not every reply measured"))));
    verdict(pause_out == TAS_EV_PASS ? "PASS" : (pause_out == TAS_EV_FAIL ? "FAIL" : "INCONCLUSIVE"), "STATUS_RESTART", index, id->device_id, why);
    rec = tas_ev_record_reset(query_valid(&qt), &qt.q, query_valid(&qe), &qe.q, &op, event);
    if (tas_status_observable(query_valid(&qe), &qe.q)) {
        TAS_STATUS_MATCH m;

        tas_status_match(&qe.q, &op.schedule, &m);
        printf("    [EVIDENCE] RECORD_RESTART: the reply's registers against the committed schedule: %s, mismatch 0x%X (%s)\n",
               m.established ? "compared" : "NOT established", m.mismatch, !m.established ? "no R1/R2" : (m.mismatch == 0 ? "R1" : "R2"));
    } else {
        printf("    [EVIDENCE] RECORD_RESTART: the reply's registers are not observable: no R1/R2\n");
    }
    sprintf_s(why, sizeof(why), "commit %u -> %u, bracket [%llu, %llu] -> [%llu, %llu], committed schedule %s, epoch %llu -> %llu (commit %llu), "
              "next commit %u: %s", qt.q.current_commit.state, qe.q.current_commit.state, qt.q.current_commit.phc_before_commit_ns,
              qt.q.current_commit.phc_after_commit_ns, qe.q.current_commit.phc_before_commit_ns, qe.q.current_commit.phc_after_commit_ns,
              memcmp(&qe.q.current, &op.schedule, sizeof(op.schedule)) == 0 ? "kept" : "NOT kept", qt.q.context_epoch, qe.q.context_epoch,
              op.context_epoch, qe.q.next_commit.state,
              rec == TAS_EV_PASS ? "the reset commit keeps its schedule and bracket, its state fits the measured registers" :
              (rec == TAS_EV_FAIL ? "the record after the reset is wrong" :
               "the reset, the control or the register comparison is not established (see RESTART, RESEED, CONTROL_BEFORE, the evidence line)"));
    verdict(rec == TAS_EV_PASS ? "PASS" : (rec == TAS_EV_FAIL ? "FAIL" : "INCONCLUSIVE"), "RECORD_RESTART", index, id->device_id, why);
    record = read_state(h, &s);
    printf("    [EVIDENCE] record after the restart: %s%d; registers (TQAVCTRL 0x%08X BASET 0x%08X/0x%08X) against before (0x%08X 0x%08X/0x%08X), reported only (#364)\n",
           record ? "" : "unread ", record ? (int)s.armed : -1, qe.q.regs.tqavctrl, qe.q.regs.baset_h, qe.q.regs.baset_l, qt.q.regs.tqavctrl, qt.q.regs.baset_h,
           qt.q.regs.baset_l);

    /* ONCE: the query is a read-only observer of the same event (the two further queries above) */
    if (trigger->effect_open) {
        verdict("INCONCLUSIVE", "ONCE", index, id->device_id, "the end of the restart is not shown (see RESTART): a change could still come from it");
    } else {
        meta_line("ONCE", index, id->device_id, &qe, &qy, 0, "two further queries after the same event");
    }

    /* STALE_VIEW: the pair from before the event, told apart by the driver's record of this arm and this operation */
    if (!event) {
        verdict("INCONCLUSIVE", "STALE_VIEW", index, id->device_id, "the invalidating event is not established (see RESTART and RESEED): whether the old pair is stale is "
                "not judged");
    } else {
#ifndef NDEBUG
        AVB_DEBUG_PHC_HOLD_REQUEST armed, r, d;
        IOCTL_VERSION ver = {0};
        TAS_STALE_VIEW stale = TAS_STALE_NOT_JUDGED;
        LONG sta = (LONG)AVB_NTSTATUS_UNAVAILABLE, stact = (LONG)AVB_NTSTATUS_UNAVAILABLE, stq = (LONG)AVB_NTSTATUS_UNAVAILABLE, std;
        DWORD hinfo = 0;
        BOOL mine;

        ZeroMemory(&armed, sizeof(armed));
        ZeroMemory(&r, sizeof(r));
        ZeroMemory(&d, sizeof(d));
        ZeroMemory(&op, sizeof(op));
        if (DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &ver, sizeof(ver), &ver, sizeof(ver), &br, NULL) && br >= sizeof(ver) &&
            (ver.Flags & AVB_VERSION_FLAG_DEBUG_BUILD) && read_phc(h, &phc)) {
            sta = holdctl(h, AVB_DEBUG_PHC_HOLD_ARM, AVB_DEBUG_PHC_HOLD_MIN_HOLD_MS, META_STALE_ARM_MS, &armed, &hinfo);
            holdctl_print("ARM for the recorded result", sta, hinfo, &armed);
        }
        if (sta == 0) {
            build_op(&op, id->net_luid, &qt.q, (phc + BASE_LEAD_NS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS, frame);   /* the pair before the event */
            op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
            information = 0;
            stact = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE, &op, sizeof(op), &op, sizeof(op), &information);
            stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &hinfo);
            holdctl_print("QUERY after the old-pair ACTIVATE", stq, hinfo, &r);
            std = holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &hinfo);
            holdctl_print("DISARM", std, hinfo, &d);
        }
        mine = sta == 0 && stq == 0 && armed.arm_id != 0 && r.arm_id == armed.arm_id && r.activate_op_id == op.client_op_id && op.client_op_id != 0 &&
               r.net_luid == id->net_luid && r.context_epoch == qt.q.context_epoch && r.activate_arrival_seq > r.armed_seq;
        if (mine) {
            stale = tas_stale_view(r.activate_result);
        }
        sprintf_s(why, sizeof(why), "ACTIVATE op=0x%016llX with the old pair (generation %llu, epoch %llu): ntstatus=0x%08lX information=%lu; recorded for this arm %llu "
                  "and op: %s result %u: %s", op.client_op_id, qt.q.generation, qt.q.context_epoch, (unsigned long)stact, (unsigned long)information, armed.arm_id,
                  mine ? "yes," : "no,", r.activate_result, stale == TAS_STALE_REFUSED ? "STATE_CONFLICT, the old view is refused" :
                  (stale == TAS_STALE_STILL_CURRENT ? "it passed the metadata check, the old view is still current (STATE_CONFLICT required)" : "not judged"));
        verdict(stale == TAS_STALE_REFUSED ? "PASS" : (stale == TAS_STALE_STILL_CURRENT ? "FAIL" : "INCONCLUSIVE"), "STALE_VIEW", index, id->device_id, why);
#else
        verdict("INCONCLUSIVE", "STALE_VIEW", index, id->device_id, "Release build: the recorded result is Debug-only, not exercised (never PASS)");
#endif
    }
    return qt.q.context_epoch;
}

/** NEW_CONTEXT: after the owned NIC cycle, the pair and the record of the context the adapter has now */
static void meta_new_context(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u64 old_epoch)
{
    HANDLE h = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    AVB_TAS_STATE s;
    QUERY_READ q;
    TAS_NEW_CONTEXT c;
    BOOL record = FALSE, valid = FALSE;
    char why[400];

    ZeroMemory(&q, sizeof(q));
    ZeroMemory(&s, sizeof(s));
    if (h != INVALID_HANDLE_VALUE) {
        record = read_state(h, &s);
        query(h, &q);
        print_query("in the context after the cleanup", &q);
        valid = query_valid(&q);
        CloseHandle(h);
    }
    c = owned_ops_settled(&g_ops, id->net_luid, 0) ? tas_new_context(old_epoch, valid, q.q.context_epoch, q.q.generation, record, s.armed == AVB_TAS_STATE_CLEAN)
                                                   : TAS_NEW_CONTEXT_NOT_SHOWN;
    sprintf_s(why, sizeof(why), "epoch %llu (the old one %llu), generation %llu, record %s%d: %s", q.q.context_epoch, old_epoch, q.q.generation, record ? "" : "unread ",
              record ? (int)s.armed : -1, c == TAS_NEW_CONTEXT_OK ? "a new context starts at 1 and CLEAN" :
              (c == TAS_NEW_CONTEXT_VIOLATION ? "a new epoch that does not start at generation 1 with a CLEAN record" :
               "no new context is shown, or an operation of this test is still open"));
    verdict(c == TAS_NEW_CONTEXT_OK ? "PASS" : (c == TAS_NEW_CONTEXT_VIOLATION ? "FAIL" : "INCONCLUSIVE"), "NEW_CONTEXT", index, id->device_id, why);
}

#ifndef NDEBUG
/* ---- --phc-hold-control, #505 2026-12-03: ACCESS_HOLDCTL, CMP_UNHELD/CMP_HELD, TEARDOWN_ARMED, TEARDOWN_HOLDING ----
 * Each case establishes its own prerequisites on its own handles and depends on no earlier line or cleanup. A case manages only
 * an arm it acquired itself: an arm or hold it did not acquire is reported and left alone. Arm ids restart per context, so an arm is
 * identified by its pair (context epoch, arm id). The teardown cases use the bounded NIC cycle of the primary cleanup (cm_bounded,
 * wait_for_adapter, the same bounds); it detaches the filter, which resets the PHC, so their own final verification does not compare
 * the PHC with before. User-mode return times and configured hold or arm timeouts are never evidence of the driver's internal order
 * (#505): what is not observed is reported as not established, each observed part on its own line. */
/* The compared PHC_OFFSET_ADJUST, sent unheld and held (#505 r4): 10 ms, above every measured uncertainty of the effect - at most
 * 1.89 ms in the V2 spans of run 191927 (2.73 ms with GET_CLOCK_CONFIG in 174916) - so a correct step is resolved (PASS needs the
 * uncertainty below the request). 1000 ns (r2, r3) was not resolvable; its I210 CMP_HELD_EFFECT FAIL (191927) stays recorded */
#define HOLDCTL_CMP_OFFSET_NS 10000000LL
#define HOLDCTL_CMP_HOLD_MS   400u     /* the held comparison case's hold, the same as HOLD's */
#define HOLDCTL_CMP_FREE_MS   500u     /* the step-free interval before and after a compared step: the rate on each side */

static BOOL holdctl_active(const AVB_DEBUG_PHC_HOLD_REQUEST *r)
{
    return r->state == AVB_DEBUG_PHC_HOLD_ARMED || r->state == AVB_DEBUG_PHC_HOLD_HOLDING;
}

static double holdctl_qpc_ms(LONGLONG from, LONGLONG to)
{
    LARGE_INTEGER f;

    QueryPerformanceFrequency(&f);
    return (double)(to - from) * 1000.0 / (double)f.QuadPart;
}

static LONGLONG holdctl_qpc(void)
{
    LARGE_INTEGER t;

    QueryPerformanceCounter(&t);
    return t.QuadPart;
}

/* ACCESS_HOLDCTL: the control requires FILE_WRITE_ACCESS. On a read-only handle bound to the adapter, ARM and QUERY are refused
 * STATUS_ACCESS_DENIED with no output, and a QUERY on the case's own read-write handle shows the control state unchanged */
static void holdctl_access(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    AVB_DEBUG_PHC_HOLD_REQUEST b, x, y, a, d;
    HANDLE hw, hr;
    LONG stb, sta, stq, stx;
    DWORD ib = 0, ia = 0, iq = 0, ix = 0;
    char why[512];

    printf("\n  --- ACCESS_HOLDCTL: the control on a read-only bound handle ---\n");
    hw = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    if (hw == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", "ACCESS_HOLDCTL", index, id->device_id, "no read-write handle could be bound for the comparison QUERY");
        return;
    }
    hr = open_bound(GENERIC_READ, id->net_luid);
    if (hr == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", "ACCESS_HOLDCTL", index, id->device_id, "cannot open and bind a read-only handle");
        CloseHandle(hw);
        return;
    }
    stb = holdctl(hw, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &b, &ib);
    holdctl_print("QUERY before, read-write handle", stb, ib, &b);
    if (stb != 0 || ib != sizeof(b) || holdctl_active(&b)) {
        sprintf_s(why, sizeof(why), "the control state before is %s (QUERY 0x%08lX, state %u): an unchanged state would decide nothing; an arm this "
                  "case did not acquire is left alone", stb != 0 || ib != sizeof(b) ? "not readable" : "active and can change by itself",
                  (unsigned long)stb, b.state);
        verdict("INCONCLUSIVE", "ACCESS_HOLDCTL", index, id->device_id, why);
        CloseHandle(hr);
        CloseHandle(hw);
        return;
    }
    sta = holdctl(hr, AVB_DEBUG_PHC_HOLD_ARM, 400u, HOLDCTL_ARM_TIMEOUT_MS, &x, &ia);
    printf("    [EVIDENCE] ARM on the read-only handle: ntstatus=0x%08lX information=%lu\n", (unsigned long)sta, (unsigned long)ia);
    stq = holdctl(hr, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &y, &iq);
    printf("    [EVIDENCE] QUERY on the read-only handle: ntstatus=0x%08lX information=%lu\n", (unsigned long)stq, (unsigned long)iq);
    CloseHandle(hr);
    stx = holdctl(hw, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &a, &ix);
    holdctl_print("QUERY after, read-write handle", stx, ix, &a);
    if (sta == 0 && ia == sizeof(x) && x.state == AVB_DEBUG_PHC_HOLD_ARMED && x.arm_id != 0 && x.arm_id != b.arm_id) {
        LONG std = holdctl(hw, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &ib);   /* the arm this case acquired; it is reported FAIL below */
        holdctl_print("DISARM of the arm the read-only ARM acquired", std, ib, &d);
    }
    CloseHandle(hw);
    sprintf_s(why, sizeof(why), "read-only ARM 0x%08lX (%lu bytes), QUERY 0x%08lX (%lu bytes); state before (epoch %llu, arm %llu) %u holds %u seq %llu, after "
              "(epoch %llu, arm %llu) %u holds %u seq %llu: required STATUS_ACCESS_DENIED with no output for both and the state unchanged",
              (unsigned long)sta, (unsigned long)ia, (unsigned long)stq, (unsigned long)iq, b.context_epoch, b.arm_id, b.state, b.holds_completed,
              b.armed_seq, a.context_epoch, a.arm_id, a.state, a.holds_completed, a.armed_seq);
    verdict(sta == (LONG)STATUS_ACCESS_DENIED && ia == 0 && stq == (LONG)STATUS_ACCESS_DENIED && iq == 0 && stx == 0 && ix == sizeof(a) &&
            a.context_epoch == b.context_epoch && a.arm_id == b.arm_id && a.state == b.state && a.holds_completed == b.holds_completed &&
            a.armed_seq == b.armed_seq ? "PASS" : "FAIL", "ACCESS_HOLDCTL", index, id->device_id, why);
}

typedef struct {
    BOOL ran, disabled, enabled;
    LONGLONG d0, d1;   /* QPC before CM_Disable_DevNode was called and after it returned (or its bound ended) */
    SYSTEMTIME w0, w1; /* #505 r3: local time at the same two points, to place DbgView's FilterDetach lines (evidence only, no verdict) */
    HANDLE h;          /* bound to the returned adapter, or INVALID_HANDLE_VALUE */
} HOLDCTL_CYCLE;

/* The bounded NIC cycle of the primary cleanup: disable, 3 s, enable, the adapter back with the same identity and bound */
static void holdctl_cycle(DEVINST inst, const AVB_ADAPTER_IDENTITY_REQUEST *id, HOLDCTL_CYCLE *c)
{
    c->ran = TRUE;
    GetLocalTime(&c->w0);
    c->d0 = holdctl_qpc();
    c->disabled = cm_bounded(inst, FALSE, DISABLE_BOUND_MS);
    c->d1 = holdctl_qpc();
    GetLocalTime(&c->w1);
    printf("    [EVIDENCE] local time: disable called %02u:%02u:%02u.%03u, returned %02u:%02u:%02u.%03u (to place DbgView lines; DbgView stamps capture "
           "time, evidence only)\n", c->w0.wHour, c->w0.wMinute, c->w0.wSecond, c->w0.wMilliseconds, c->w1.wHour, c->w1.wMinute, c->w1.wSecond,
           c->w1.wMilliseconds);
    if (c->disabled) {
        Sleep(TAS_CYCLE_PAUSE_MS);
        c->enabled = cm_bounded(inst, TRUE, ENABLE_BOUND_MS);
    } else {
        printf("    enable not attempted: the disable did not complete and may still be pending in Windows\n");
    }
    c->h = c->enabled ? wait_for_adapter(id) : INVALID_HANDLE_VALUE;
}

/* The case's own final verification after its NIC cycle: the adapter back and bound, its hardware PHC running (two REGISTER_DERIVED
 * V2 samples; it rises by more than half the wall time measured by QPC between them), the control readable on the context the adapter
 * has now and neither ARMED nor HOLDING, and no reseed of the case still running. Another time source is reported, never judged as
 * the PHC. The link is waited for (bounded) and printed, never judged. Closes c->h */
static void holdctl_teardown_final(const char *line, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, HOLDCTL_CYCLE *c, BOOL worker_running)
{
    AVB_DEBUG_PHC_HOLD_REQUEST n;
    MIB_IF_ROW2 row;
    DWORD start, info = 0;
    LONG st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    HOLDCTL_HWREAD v0, v1;
    double wall_ms, half_ms;
    BOOL read0, read1, hw, link = FALSE, running;
    char why[800];

    if (!c->ran) {
        verdict("INCONCLUSIVE", line, index, id->device_id, "no NIC cycle of this case ran: nothing of it to verify (never PASS)");
        return;
    }
    if (c->h == INVALID_HANDLE_VALUE) {
        sprintf_s(why, sizeof(why), "the case's NIC cycle did not complete (disable %s, enable %s) or the adapter did not return within %d ms; a timed-out "
                  "disable may still be pending in Windows. Operator: NIC cycle of this adapter", c->disabled ? "completed" : "NOT completed",
                  c->enabled ? "completed" : "NOT completed", RETURN_BOUND_MS);
        verdict("CLEANUP_FAILED", line, index, id->device_id, why);
        return;
    }
    start = GetTickCount();
    while (GetTickCount() - start < RETURN_BOUND_MS) {
        if (read_if(id->net_luid, &row) && row.OperStatus == IfOperStatusUp) {
            link = TRUE;
            break;
        }
        Sleep(TAS_CYCLE_RETRY_MS);
    }
    printf("    [EVIDENCE] %s: link %s after %lu ms (printed, not judged)\n", line, link ? "up" : "NOT up", (unsigned long)(GetTickCount() - start));
    holdctl_hwread(c->h, &v0);
    Sleep(50);
    holdctl_hwread(c->h, &v1);
    read0 = v0.ok;
    read1 = v1.ok;
    hw = holdctl_hw(&v0) && holdctl_hw(&v1);
    wall_ms = (holdctl_qpc_ms(v0.q0, v1.q0) + holdctl_qpc_ms(v0.q1, v1.q1)) / 2.0;   /* read centre to read centre */
    half_ms = (holdctl_qpc_ms(v0.q0, v0.q1) + holdctl_qpc_ms(v1.q0, v1.q1)) / 2.0;
    running = hw && (double)(v1.phc - v0.phc) > wall_ms * 0.5 * (double)NS_PER_MS;
    st = holdctl(c->h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &n, &info);
    holdctl_print("QUERY at the final verification", st, info, &n);
    CloseHandle(c->h);
    c->h = INVALID_HANDLE_VALUE;
    sprintf_s(why, sizeof(why), "adapter returned and bound; V2 time %lld -> %lld across %.1f ms (QPC, +-%.1f ms), sources %s/%s (%s); control (epoch %llu, "
              "arm %llu) state %u (QUERY 0x%08lX); reseed of this case %s", v0.phc, v1.phc, wall_ms, half_ms, holdctl_src_name(&v0), holdctl_src_name(&v1),
              !(read0 && read1) ? "NOT read" : (!hw ? "not the hardware PHC: not judged" : (running ? "hardware PHC running" : "hardware PHC NOT running")),
              n.context_epoch, n.arm_id, n.state, (unsigned long)st, worker_running ? "STILL RUNNING" : "not running");
    if (worker_running || !(read0 && read1) || !hw || st != 0) {
        verdict("INCONCLUSIVE_RESTORATION", line, index, id->device_id, why);
    } else {
        verdict(running && !holdctl_active(&n) ? "PASS" : "CLEANUP_FAILED", line, index, id->device_id, why);
    }
}

/* Prerequisites both teardown cases establish themselves: the device node, a bound control handle, a readable control state with no
 * active arm (an arm this case did not acquire is left alone), then the case's own ARM with its identity. FALSE: reported, nothing
 * of the case is left (an arm it acquired with a wrong identity is disarmed again) */
static BOOL holdctl_teardown_setup(const char *line, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 hold_ms, avb_u32 timeout_ms,
                                   DEVINST *inst, HANDLE *h, AVB_DEBUG_PHC_HOLD_REQUEST *a, LONGLONG *qa0)
{
    AVB_DEBUG_PHC_HOLD_REQUEST b, d;
    DWORD info = 0;
    LONG st;
    char why[512];

    *h = INVALID_HANDLE_VALUE;
    if (!find_devinst(id->net_luid, inst)) {
        verdict("BLOCKED", line, index, id->device_id, "the adapter's device node was not found: no NIC cycle can be requested");
        return FALSE;
    }
    *h = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    if (*h == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", line, index, id->device_id, "no handle could be bound to this adapter (OPEN_ADAPTER_BY_LUID)");
        return FALSE;
    }
    st = holdctl(*h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &b, &info);
    holdctl_print("QUERY before the case's ARM", st, info, &b);
    if (st != 0 || info != sizeof(b) || holdctl_active(&b)) {
        sprintf_s(why, sizeof(why), "the control state is %s (QUERY 0x%08lX, epoch %llu, arm %llu, state %u): an arm this case did not acquire is left "
                  "alone, so the case cannot establish its own", st != 0 || info != sizeof(b) ? "not readable" : "active", (unsigned long)st,
                  b.context_epoch, b.arm_id, b.state);
        verdict("INCONCLUSIVE", line, index, id->device_id, why);
        CloseHandle(*h);
        *h = INVALID_HANDLE_VALUE;
        return FALSE;
    }
    *qa0 = holdctl_qpc();
    st = holdctl(*h, AVB_DEBUG_PHC_HOLD_ARM, hold_ms, timeout_ms, a, &info);
    holdctl_print("the case's own ARM", st, info, a);
    if (st != 0 || info != sizeof(*a) || a->state != AVB_DEBUG_PHC_HOLD_ARMED || a->arm_id == 0 || a->arm_id == b.arm_id ||
        a->net_luid != id->net_luid || a->context_epoch == 0 || a->context_epoch != b.context_epoch) {
        if (st == 0) {
            LONG std = holdctl(*h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);   /* accepted: it is this case's own arm */
            holdctl_print("DISARM of the case's own arm", std, info, &d);
        }
        sprintf_s(why, sizeof(why), "the case's own ARM is not established: 0x%08lX state %u (epoch %llu, arm %llu; before %llu, %llu) luid 0x%016llX",
                  (unsigned long)st, a->state, a->context_epoch, a->arm_id, b.context_epoch, b.arm_id, a->net_luid);
        verdict("INCONCLUSIVE", line, index, id->device_id, why);
        CloseHandle(*h);
        *h = INVALID_HANDLE_VALUE;
        return FALSE;
    }
    return TRUE;
}

/* The context the adapter has after the cycle, told apart from the one the case armed by the epoch: the new one must start IDLE with
 * no hold. Returns the line's tag; why gets the comparison */
static const char *holdctl_new_context(const HOLDCTL_CYCLE *c, const AVB_DEBUG_PHC_HOLD_REQUEST *old, AVB_DEBUG_PHC_HOLD_REQUEST *n, LONG *stn,
                                       const avb_u64 luid, char *why, size_t bytes)
{
    DWORD info = 0;

    *stn = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    ZeroMemory(n, sizeof(*n));
    if (c->h != INVALID_HANDLE_VALUE) {
        *stn = holdctl(c->h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, n, &info);
        holdctl_print("QUERY on the context after the cycle", *stn, info, n);
    }
    sprintf_s(why, bytes, "(epoch, arm) armed (%llu, %llu), after the cycle (%llu, %llu) state %u holds %u luid 0x%016llX (QUERY 0x%08lX); arm ids restart "
              "per context, only the pair identifies an arm", old->context_epoch, old->arm_id, n->context_epoch, n->arm_id, n->state,
              n->holds_completed, n->net_luid, (unsigned long)*stn);
    if (*stn != 0 || n->context_epoch == 0) {
        return "INCONCLUSIVE";   /* not measured, or no epoch: the two contexts cannot be told apart */
    }
    if (n->context_epoch == old->context_epoch || n->net_luid != luid || n->state != AVB_DEBUG_PHC_HOLD_IDLE || n->holds_completed != 0) {
        return "FAIL";
    }
    return "PASS";
}

/* #505 r4: TEARDOWN_ARMED / TEARDOWN_HOLDING from the driver's teardown record (Debug-only action TEARDOWN), read on the bound handle of
 * the context the adapter has after the cycle. The record is the last detach of a context of this NET_LUID: the control state (state)
 * and a marker (reserved_in) taken where that detach starts the remove-lock drain - new requests are refused from there - and the arm's
 * evidence after the drain returned (reserved_out: the state then, plus AVB_DEBUG_PHC_HOLD_TD_WRITE_PENDING when a held reseed's write
 * was still marked in flight). Only a record of the case's own (luid, epoch, arm id) is judged; a condition the case did not reach at
 * the drain entry is INCONCLUSIVE, a record against the contract FAIL.
 *   ARMED:   ARMED at the drain entry, and in the record the driver takes on the release path itself - immediately before the context's
 *            memory is freed, AVB_DEBUG_PHC_HOLD_TD_AT_RELEASE (#505 r5) - still not consumed (no hold, no write marker, no hold counted,
 *            nothing in flight): the unused arm ends unconsumed with its context. Without that flag: INCONCLUSIVE.
 *   HOLDING: HOLDING at the drain entry (its hold began before the entry marker), and after the drain RELEASED with its end after the
 *            entry marker, one more hold counted, the reseed's end recorded (its write done after the hold, or its real error without a
 *            write) and nothing in flight: the active hold was drained before the context went. The reseed's result is printed only */
static const char *holdctl_teardown_judge(const HOLDCTL_CYCLE *c, const AVB_DEBUG_PHC_HOLD_REQUEST *own, BOOL holding, avb_u64 luid, char *why,
                                          size_t bytes)
{
    AVB_DEBUG_PHC_HOLD_REQUEST t;
    DWORD info = 0;
    LONG st;
    avb_u32 after;
    BOOL pending, at_release, ok;

    if (c->h == INVALID_HANDLE_VALUE) {
        sprintf_s(why, bytes, "no bound handle on the context after the cycle: the teardown record is not read, so the state at the detach is NOT "
                  "ESTABLISHED (never PASS)");
        return "INCONCLUSIVE";
    }
    st = holdctl(c->h, AVB_DEBUG_PHC_HOLD_TEARDOWN, 0, 0, &t, &info);
    holdctl_print("TEARDOWN record on the context after the cycle", st, info, &t);
    if (st != 0 || info != sizeof(t)) {
        sprintf_s(why, bytes, "the driver's teardown record is not served (TEARDOWN 0x%08lX, %lu bytes): the state of the own arm at the detach is "
                  "NOT ESTABLISHED; user-mode times and configured timeouts are no evidence (never PASS)", (unsigned long)st, (unsigned long)info);
        return "INCONCLUSIVE";
    }
    after = t.reserved_out & 0xFFu;
    pending = (t.reserved_out & AVB_DEBUG_PHC_HOLD_TD_WRITE_PENDING) != 0;
    at_release = (t.reserved_out & AVB_DEBUG_PHC_HOLD_TD_AT_RELEASE) != 0;
    printf("    [EVIDENCE] TEARDOWN record: luid 0x%016llX (epoch, arm) (%llu, %llu) state at the drain entry %u, entry marker %llu, state after the "
           "drain %u, write in flight after the drain %d, taken on the release path %d, holds %u (at the case's ARM %u)\n", t.net_luid, t.context_epoch,
           t.arm_id, t.state, t.reserved_in, after, pending, at_release, t.holds_completed, own->holds_completed);
    if (t.net_luid != luid || t.context_epoch != own->context_epoch || t.arm_id != own->arm_id) {
        sprintf_s(why, bytes, "the record is not of the case's own arm: (luid, epoch, arm) record (0x%016llX, %llu, %llu), own (0x%016llX, %llu, %llu); "
                  "NOT ESTABLISHED (never PASS)", t.net_luid, t.context_epoch, t.arm_id, luid, own->context_epoch, own->arm_id);
        return "INCONCLUSIVE";
    }
    if (t.reserved_in == 0 || t.armed_seq == 0 || t.armed_seq >= t.reserved_in) {
        sprintf_s(why, bytes, "inconsistent record: entry marker %llu, armed %llu (the arm must precede the drain entry)", t.reserved_in, t.armed_seq);
        return "FAIL";
    }
    if (!holding) {
        if (t.state != AVB_DEBUG_PHC_HOLD_ARMED) {
            sprintf_s(why, bytes, "the own arm was in state %u, not ARMED, when the drain began: the case's condition is not reached (never PASS)", t.state);
            return "INCONCLUSIVE";
        }
        if (!at_release) {
            sprintf_s(why, bytes, "own (epoch, arm) (%llu, %llu) ARMED at the drain entry (marker %llu), but the record was not taken on the release path "
                      "(immediately before the context's memory is freed): that the unused arm ends with its context unconsumed is NOT ESTABLISHED "
                      "(never PASS)", t.context_epoch, t.arm_id, t.reserved_in);
            return "INCONCLUSIVE";
        }
        ok = (after == AVB_DEBUG_PHC_HOLD_ARMED || after == AVB_DEBUG_PHC_HOLD_EXPIRED) && t.hold_begin_seq == 0 && t.hold_end_seq == 0 &&
             t.phc_write_enter_seq == 0 && t.phc_write_done_seq == 0 && t.holds_completed == own->holds_completed && !pending;
        sprintf_s(why, bytes, "own (epoch, arm) (%llu, %llu): ARMED at the drain entry (marker %llu, armed %llu); immediately before its context is freed "
                  "state %u, hold %llu..%llu, write %llu..%llu, holds %u (at ARM %u), write in flight %d: required not consumed and nothing in flight, "
                  "so the unused arm ends unconsumed with its context", t.context_epoch, t.arm_id,
                  t.reserved_in, t.armed_seq, after, t.hold_begin_seq, t.hold_end_seq, t.phc_write_enter_seq, t.phc_write_done_seq, t.holds_completed,
                  own->holds_completed, pending);
        return ok ? "PASS" : "FAIL";
    }
    if (t.state != AVB_DEBUG_PHC_HOLD_HOLDING) {
        sprintf_s(why, bytes, "the own arm was in state %u, not HOLDING, when the drain began (hold %llu..%llu, entry marker %llu): the case's condition "
                  "is not reached (never PASS)", t.state, t.hold_begin_seq, t.hold_end_seq, t.reserved_in);
        return "INCONCLUSIVE";
    }
    ok = t.hold_begin_seq != 0 && t.hold_begin_seq < t.reserved_in && t.hold_end_seq > t.reserved_in && after == AVB_DEBUG_PHC_HOLD_RELEASED &&
         t.holds_completed == own->holds_completed + 1u && !pending &&
         ((t.phc_write_done_seq != 0 && t.phc_write_enter_seq > t.hold_end_seq && t.phc_write_done_seq > t.phc_write_enter_seq) ||
          (t.phc_write_enter_seq == 0 && t.phc_write_done_seq == 0 && t.phc_rc != 0));
    sprintf_s(why, bytes, "own (epoch, arm) (%llu, %llu): HOLDING at the drain entry (marker %llu, hold began %llu); after the drain state %u, hold ended %llu "
              "(%u us), write %llu..%llu rc %d (printed, not judged), holds %u (at ARM %u), write in flight %d: required the hold ended after the "
              "entry, released, its reseed's end recorded and nothing in flight", t.context_epoch, t.arm_id, t.reserved_in, t.hold_begin_seq, after,
              t.hold_end_seq, t.hold_elapsed_us, t.phc_write_enter_seq, t.phc_write_done_seq, t.phc_rc, t.holds_completed, own->holds_completed, pending);
    return ok ? "PASS" : "FAIL";
}

/* One verdict on every line of a list: a case that cannot run says so on each of its lines, none is dropped */
static void holdctl_lines(const char *const *lines, unsigned n, const char *tag, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const char *why)
{
    unsigned k;

    for (k = 0; k < n; k++) {
        verdict(tag, lines[k], index, id->device_id, why);
    }
}

/* _CYCLE: the bounded NIC cycle ended: disable and enable completed within their bounds and the adapter returned bound */
static void holdctl_cycle_verdict(const char *line, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const HOLDCTL_CYCLE *c)
{
    char why[320];

    sprintf_s(why, sizeof(why), "disable %s after %.1f ms (bound %u ms), enable %s, adapter %s (bound %d ms)", c->disabled ? "completed" : "NOT completed",
              holdctl_qpc_ms(c->d0, c->d1), DISABLE_BOUND_MS, c->enabled ? "completed" : (c->disabled ? "NOT completed" : "not attempted"),
              c->h != INVALID_HANDLE_VALUE ? "returned and bound" : "NOT returned", RETURN_BOUND_MS);
    verdict(c->disabled && c->enabled && c->h != INVALID_HANDLE_VALUE ? "PASS" : "FAIL", line, index, id->device_id, why);
}

/* TEARDOWN_ARMED: the case's own unused arm, then the bounded NIC cycle. The observed parts, each on its own line:
 *   _OBSERVED     the own arm (epoch, arm id) is ARMED in a QUERY that returned before the disable was called
 *   _CYCLE        disable and enable complete within their bounds and the adapter returns bound
 *   _NEW_CONTEXT  the context after the cycle has another epoch and starts IDLE with no hold
 * TEARDOWN_ARMED itself - the arm still ARMED when the detach began its drain, and not consumed by it - only from the driver's teardown
 * record (holdctl_teardown_judge). Neither the configured arm timeout nor user-mode times are evidence of it. The cycle runs once the
 * case holds its arm, whatever else was observed */
static void holdctl_teardown_armed(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    static const char *const rest[] = { "TEARDOWN_ARMED_CYCLE", "TEARDOWN_ARMED_NEW_CONTEXT", "TEARDOWN_ARMED" };
    AVB_DEBUG_PHC_HOLD_REQUEST a, q, n;
    HOLDCTL_CYCLE c;
    DEVINST inst = 0;
    HANDLE h;
    LONG stq, stn;
    DWORD info = 0;
    LONGLONG qa0 = 0, qq0, qq1;
    const char *tag;
    char why[700], ctx[400];

    printf("\n  --- TEARDOWN_ARMED: the case's own unused arm, then the bounded NIC cycle ---\n");
    ZeroMemory(&c, sizeof(c));
    c.h = INVALID_HANDLE_VALUE;
    if (!holdctl_teardown_setup("TEARDOWN_ARMED_OBSERVED", index, id, 400u, AVB_DEBUG_PHC_HOLD_MAX_ARM_TIMEOUT_MS, &inst, &h, &a, &qa0)) {
        holdctl_lines(rest, 3, "INCONCLUSIVE", index, id, "the case's own arm is not established (see TEARDOWN_ARMED_OBSERVED): not exercised (never PASS)");
        holdctl_teardown_final("TEARDOWN_ARMED_CLEANUP", index, id, &c, FALSE);
        return;
    }
    qq0 = holdctl_qpc();
    stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q, &info);
    qq1 = holdctl_qpc();
    holdctl_print("QUERY immediately before the NIC cycle", stq, info, &q);
    CloseHandle(h);   /* an open bound handle must not hold the adapter context across the detach */
    holdctl_cycle(inst, id, &c);
    printf("    [EVIDENCE] TEARDOWN_ARMED, QPC ms from before the ARM (evidence only, no order claim): QUERY [%.1f, %.1f], disable called %.1f and "
           "returned %.1f; the arm timeout of %u ms is configured, not observed\n", holdctl_qpc_ms(qa0, qq0), holdctl_qpc_ms(qa0, qq1),
           holdctl_qpc_ms(qa0, c.d0), holdctl_qpc_ms(qa0, c.d1), AVB_DEBUG_PHC_HOLD_MAX_ARM_TIMEOUT_MS);

    if (stq != 0 || info != sizeof(q)) {
        sprintf_s(why, sizeof(why), "the QUERY before the cycle is not readable (0x%08lX, %lu bytes)", (unsigned long)stq, (unsigned long)info);
        verdict("INCONCLUSIVE", "TEARDOWN_ARMED_OBSERVED", index, id->device_id, why);
    } else {
        sprintf_s(why, sizeof(why), "own (epoch, arm) (%llu, %llu); QUERY (%llu, %llu) state %u, returned %.1f ms before the disable was called", a.context_epoch,
                  a.arm_id, q.context_epoch, q.arm_id, q.state, holdctl_qpc_ms(qq1, c.d0));
        verdict(q.state == AVB_DEBUG_PHC_HOLD_ARMED && q.arm_id == a.arm_id && q.context_epoch == a.context_epoch ? "PASS" : "FAIL",
                "TEARDOWN_ARMED_OBSERVED", index, id->device_id, why);
    }
    holdctl_cycle_verdict("TEARDOWN_ARMED_CYCLE", index, id, &c);
    tag = holdctl_new_context(&c, &a, &n, &stn, id->net_luid, ctx, sizeof(ctx));
    verdict(tag, "TEARDOWN_ARMED_NEW_CONTEXT", index, id->device_id, ctx);
    tag = holdctl_teardown_judge(&c, &a, FALSE, id->net_luid, why, sizeof(why));
    verdict(tag, "TEARDOWN_ARMED", index, id->device_id, why);
    holdctl_teardown_final("TEARDOWN_ARMED_CLEANUP", index, id, &c, FALSE);
}

/* TEARDOWN_HOLDING: a PHC_OFFSET_ADJUST of the case on its own handle consumes the case's arm (hold 2000 ms), then the bounded NIC cycle.
 * The observed parts, each on its own line:
 *   _OBSERVED      HOLDING of the own arm (epoch, arm id) in a QUERY that returned before the disable was called
 *   _CYCLE         disable and enable complete within their bounds and the adapter returns bound
 *   _WORKER        the held request's end is observed within its bound (its result is printed, not judged)
 *   _RESOURCES     the request's own handle was closed and its thread handle and storage were freed
 *   _NEW_CONTEXT   the context after the cycle has another epoch and starts IDLE with no hold
 * TEARDOWN_HOLDING itself - the hold still active when the detach began its drain, and drained by it - only from the driver's teardown
 * record (holdctl_teardown_judge). User-mode return times and the configured hold are no evidence of it (#505); IDLE on the new context
 * says nothing about the old hold. DbgView lines, when captured, are evidence only */
static void holdctl_teardown_holding(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    static const char *const rest[] = { "TEARDOWN_HOLDING_CYCLE", "TEARDOWN_HOLDING_WORKER", "TEARDOWN_HOLDING_RESOURCES", "TEARDOWN_HOLDING_NEW_CONTEXT",
                                        "TEARDOWN_HOLDING" };
    AVB_DEBUG_PHC_HOLD_REQUEST a, r, n;
    HOLDCTL_CYCLE c;
    HOLDCTL_PHC_JOB start, res;
    OWNED_WORKER w;
    DEVINST inst = 0;
    HANDLE h;
    LONG st = (LONG)AVB_NTSTATUS_UNAVAILABLE, stn;
    DWORD info = 0, t0;
    LONGLONG qa0 = 0, qq0 = 0, qq1 = 0;
    BOOL started, seen = FALSE, own = FALSE, done = FALSE, released = FALSE;
    const char *tag;
    char why[700], ctx[400];

    printf("\n  --- TEARDOWN_HOLDING: the case's own held reseed, then the bounded NIC cycle ---\n");
    ZeroMemory(&c, sizeof(c));
    ZeroMemory(&w, sizeof(w));
    ZeroMemory(&r, sizeof(r));
    ZeroMemory(&res, sizeof(res));
    c.h = INVALID_HANDLE_VALUE;
    if (!holdctl_teardown_setup("TEARDOWN_HOLDING_OBSERVED", index, id, AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &inst, &h, &a, &qa0)) {
        holdctl_lines(rest, 5, "INCONCLUSIVE", index, id, "the case's own arm is not established (see TEARDOWN_HOLDING_OBSERVED): not exercised (never PASS)");
        holdctl_teardown_final("TEARDOWN_HOLDING_CLEANUP", index, id, &c, FALSE);
        return;
    }
    ZeroMemory(&start, sizeof(start));
    start.luid = id->net_luid;
    start.offset_ns = 1000;
    started = owned_worker_start(&w, holdctl_phc_worker, &start, sizeof(start));
    t0 = GetTickCount();
    while (started && GetTickCount() - t0 < HOLDCTL_HOLDING_MS) {
        qq0 = holdctl_qpc();
        st = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
        qq1 = holdctl_qpc();
        if (st == 0 && r.state == AVB_DEBUG_PHC_HOLD_HOLDING) {
            seen = TRUE;
            own = r.arm_id == a.arm_id && r.context_epoch == a.context_epoch;
            break;
        }
        Sleep(2);
    }
    holdctl_print("QUERY at the end of the HOLDING poll", st, info, &r);
    CloseHandle(h);   /* the reseed's own handle stays open with its request in flight: that is the case */
    holdctl_cycle(inst, id, &c);   /* runs once the case holds its arm, whatever was observed */
    if (started) {
        if (owned_worker_wait(&w, HOLDCTL_WORKER_MS) == OWNED_WORKER_RUNNING) {
            printf("    [EVIDENCE] the held reseed did not return within %u ms after the cycle; waiting up to %u ms more\n", HOLDCTL_WORKER_MS,
                   HOLDCTL_SETTLE_MS);
            (void)owned_worker_wait(&w, HOLDCTL_SETTLE_MS);
        }
        if (owned_worker_result(&w) != NULL) {
            res = *(const HOLDCTL_PHC_JOB *)owned_worker_result(&w);   /* its end is observed: the copy outlives the release below */
            done = TRUE;
            released = res.closed && owned_worker_release(&w);   /* its own handle closed, then its thread handle and storage freed */
        }
    }
    printf("    [EVIDENCE] TEARDOWN_HOLDING, QPC ms from before the ARM (evidence only, no order claim): reseed sent %.1f, last QUERY [%.1f, %.1f], "
           "disable called %.1f and returned %.1f, reseed returned %.1f; the hold of %u ms is configured, not observed\n",
           done ? holdctl_qpc_ms(qa0, res.q0) : -1.0, holdctl_qpc_ms(qa0, qq0), holdctl_qpc_ms(qa0, qq1), holdctl_qpc_ms(qa0, c.d0),
           holdctl_qpc_ms(qa0, c.d1), done ? holdctl_qpc_ms(qa0, res.q1) : -1.0, AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS);

    if (!started) {
        verdict("INCONCLUSIVE", "TEARDOWN_HOLDING_OBSERVED", index, id->device_id, "the reseed worker could not be started: no hold to observe");
    } else if (seen && own) {
        sprintf_s(why, sizeof(why), "HOLDING of the own (epoch, arm) (%llu, %llu) in a QUERY that returned %.1f ms before the disable was called",
                  a.context_epoch, a.arm_id, holdctl_qpc_ms(qq1, c.d0));
        verdict("PASS", "TEARDOWN_HOLDING_OBSERVED", index, id->device_id, why);
    } else {
        sprintf_s(why, sizeof(why), "HOLDING of the own (epoch, arm) (%llu, %llu) not observed within 3000 ms (last QUERY 0x%08lX (%llu, %llu) state %u)",
                  a.context_epoch, a.arm_id, (unsigned long)st, r.context_epoch, r.arm_id, r.state);
        verdict("INCONCLUSIVE", "TEARDOWN_HOLDING_OBSERVED", index, id->device_id, why);
    }
    holdctl_cycle_verdict("TEARDOWN_HOLDING_CYCLE", index, id, &c);
    if (!started) {
        verdict("INCONCLUSIVE", "TEARDOWN_HOLDING_WORKER", index, id->device_id, "the reseed worker could not be started");
        verdict("INCONCLUSIVE", "TEARDOWN_HOLDING_RESOURCES", index, id->device_id, "the reseed worker could not be started");
    } else if (!done) {
        sprintf_s(why, sizeof(why), "the held request did not return within %u ms after the cycle: a waiter is left", HOLDCTL_WORKER_MS + HOLDCTL_SETTLE_MS);
        verdict("FAIL", "TEARDOWN_HOLDING_WORKER", index, id->device_id, why);
        verdict("INCONCLUSIVE", "TEARDOWN_HOLDING_RESOURCES", index, id->device_id, "the request has not returned: its handle and storage stay owned until "
                "the process ends");
        printf("    [EVIDENCE] the worker of the held reseed is left running: its handle and storage stay valid until the process ends\n");
    } else {
        sprintf_s(why, sizeof(why), "the held request's end was observed: opened=%d ntstatus=0x%08lX status=0x%X after %lu ms (the result is printed, not judged)",
                  res.opened, (unsigned long)res.st, res.status, (unsigned long)res.ms);
        verdict("PASS", "TEARDOWN_HOLDING_WORKER", index, id->device_id, why);
        sprintf_s(why, sizeof(why), "own handle closed=%d, thread handle and storage freed=%d", res.closed, released);
        verdict(released ? "PASS" : "FAIL", "TEARDOWN_HOLDING_RESOURCES", index, id->device_id, why);
    }
    tag = holdctl_new_context(&c, &a, &n, &stn, id->net_luid, ctx, sizeof(ctx));
    verdict(tag, "TEARDOWN_HOLDING_NEW_CONTEXT", index, id->device_id, ctx);
    tag = holdctl_teardown_judge(&c, &a, TRUE, id->net_luid, why, sizeof(why));
    verdict(tag, "TEARDOWN_HOLDING", index, id->device_id, why);
    holdctl_teardown_final("TEARDOWN_HOLDING_CLEANUP", index, id, &c, started && !done);
}

/* The end of a Restart's bring-up on any adapter (#505 2026-12-07), from the Debug initialization record of #412
 * (include/avb_init_fault_dbg.h) used record-only: a session of the case with no action (count 0) for its one adapter. The driver
 * then writes back every initialization attempt of that adapter at an intel_init site at the attempt's exit, under the lock that
 * admits it, with origin, site, result and QPC (comparable with QueryPerformanceCounter); nothing is failed, held or consumed. The
 * restart's attempt is origin RESTART at site BRINGUP: after its intel_init the bring-up writes no register (AvbMarkPtpReady sets
 * state only; FilterRestart then re-arms timers only for live subscriptions and, on TSN_TAS adapters, reopens the TAS query gate), so
 * its record shows the end of the restart's hardware initialization - not FilterRestart's return. A reduced copy of the client of
 * tests/ioctl/test_ioctl_dev_lifecycle.c (irf_*): the test never writes or deletes a fault value; arm and disarm go through
 * IOCTL_AVB_DBG_INITFAULT_CONTROL, the rest is read */
#define HOLDCTL_IRF_LIFETIME_S  ((unsigned)AVB_PARAM_TASACT_HOLDCTL_IRF_LIFETIME_S)                                   /* the arm's driver-enforced expiry, above the cases' bounds */
#define HOLDCTL_IRF_DRAIN_MS    (2u * AVB_INITFAULT_MAX_HOLD_MS + 5000u)   /* an attempt in flight, the bound of the #412 client */

static HKEY holdctl_irf_key(void)
{
    HKEY k = NULL;

    return RegOpenKeyExW(HKEY_LOCAL_MACHINE, AVB_INITFAULT_PARAMS_SUBKEY, 0, KEY_QUERY_VALUE, &k) == ERROR_SUCCESS ? k : NULL;
}

static LONG holdctl_irf_ctl(HANDLE h, avb_u32 op, const AVB_INITFAULT_ARM *arm, AVB_INITFAULT_CONTROL *out)
{
    DWORD got = 0;
    LONG st;

    ZeroMemory(out, sizeof(*out));
    out->version = AVB_INITFAULT_VERSION;
    out->op = op;
    if (arm != NULL) {
        out->arm = *arm;
    }
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_DBG_INITFAULT_CONTROL, out, sizeof(*out), out, sizeof(*out), &got);
    return st == 0 && got != sizeof(*out) ? (LONG)AVB_NTSTATUS_UNAVAILABLE : st;
}

static BOOL holdctl_irf_read_arm(HKEY k, AVB_INITFAULT_ARM *a)
{
    DWORD type = 0, size = sizeof(*a);

    ZeroMemory(a, sizeof(*a));
    return RegQueryValueExW(k, AVB_INITFAULT_ARM_VALUE, NULL, &type, (BYTE *)a, &size) == ERROR_SUCCESS && type == REG_BINARY &&
           size == sizeof(*a) && a->version == AVB_INITFAULT_VERSION;
}

static BOOL holdctl_irf_read_record(HKEY k, unsigned __int64 session, avb_u32 seq, AVB_INITFAULT_RECORD *r)
{
    WCHAR name[64];
    DWORD type = 0, size = sizeof(*r);

    swprintf_s(name, ARRAYSIZE(name), L"%ls%016llX_%02u", AVB_INITFAULT_LOG_PREFIX, session, seq);
    ZeroMemory(r, sizeof(*r));
    return RegQueryValueExW(k, name, NULL, &type, (BYTE *)r, &size) == ERROR_SUCCESS && type == REG_BINARY && size == sizeof(*r) &&
           r->version == AVB_INITFAULT_VERSION && r->seq == seq && r->session == session;
}

/* A new record-only session for the one adapter; *session 0 when the driver did not accept it */
static BOOL holdctl_irf_arm(HANDLE h, avb_u64 luid, unsigned __int64 *session)
{
    AVB_INITFAULT_ARM a;
    AVB_INITFAULT_CONTROL c;
    FILETIME ft;
    ULARGE_INTEGER t;
    LONG st;

    ZeroMemory(&a, sizeof(a));
    a.version = AVB_INITFAULT_VERSION;
    a.count = 0;   /* record-only: no action, so no attempt is failed, held or consumed */
    a.net_luid = luid;
    a.session = ((unsigned __int64)holdctl_qpc() ^ ((unsigned __int64)GetCurrentProcessId() << 40)) | 1u;
    GetSystemTimeAsFileTime(&ft);
    t.LowPart = ft.dwLowDateTime;
    t.HighPart = ft.dwHighDateTime;
    a.expiry_100ns = t.QuadPart + (unsigned __int64)HOLDCTL_IRF_LIFETIME_S * 10000000ULL;
    st = holdctl_irf_ctl(h, AVB_INITFAULT_OP_ARM, &a, &c);
    printf("    [EVIDENCE] initialization record session 0x%016llX (record-only, no action, expiry %u s): ARM ntstatus=0x%08lX, values deleted "
           "before arming %u\n", a.session, HOLDCTL_IRF_LIFETIME_S, (unsigned long)st, c.values_deleted);
    *session = st == 0 ? a.session : 0;
    return st == 0;
}

/* The end of the restart's bring-up in the session: the arm still the session's, not saturated, no attempt in flight, every record
 * below next_seq present, and among them exactly one of origin RESTART at site BRINGUP, with init_result 0 (a successful bring-up, as
 * the TAS query gate requires). Waits up to bound_ms; prints the session's records (QPC in ms from qref). FALSE: not shown */
static BOOL holdctl_irf_restart_end(unsigned __int64 session, DWORD bound_ms, LONGLONG qref, AVB_INITFAULT_RECORD *end)
{
    AVB_INITFAULT_ARM a;
    AVB_INITFAULT_RECORD r;
    HKEY k;
    DWORD t0 = GetTickCount();
    avb_u32 i, found = 0, missing = 0;
    BOOL complete = FALSE;

    ZeroMemory(end, sizeof(*end));
    ZeroMemory(&a, sizeof(a));
    k = session != 0 ? holdctl_irf_key() : NULL;
    if (k == NULL) {
        printf("    [EVIDENCE] initialization record: %s\n", session == 0 ? "no session of this case" : "the driver's Parameters key not readable");
        return FALSE;
    }
    for (;;) {
        found = 0;
        missing = 0;
        complete = holdctl_irf_read_arm(k, &a) && a.session == session && a.next_seq < AVB_INITFAULT_MAX_RECORDS && a.inflight == 0;
        for (i = 0; complete && i < a.next_seq; i++) {
            if (!holdctl_irf_read_record(k, session, i, &r)) {
                missing++;
            } else if (r.origin == AVB_INITFAULT_ORIGIN_RESTART && r.site == AVB_INITFAULT_SITE_BRINGUP) {
                found++;
                *end = r;
            }
        }
        if ((complete && missing == 0 && found != 0) || GetTickCount() - t0 >= bound_ms) {
            break;
        }
        Sleep(20);
    }
    for (i = 0; i < a.next_seq && i < AVB_INITFAULT_MAX_RECORDS; i++) {
        if (holdctl_irf_read_record(k, session, i, &r)) {
            printf("    [EVIDENCE] initialization record %u: origin %u site %u applied %u result %d hw_state %u -> %u, QPC from the reference "
                   "enter %.1f ms, exit %.1f ms\n", i, r.origin, r.site, r.applied, r.init_result, r.hw_state_before, r.hw_state_after,
                   holdctl_qpc_ms(qref, r.qpc_enter), holdctl_qpc_ms(qref, r.qpc_exit));
        }
    }
    printf("    [EVIDENCE] initialization record session 0x%016llX after %lu ms: arm %s, next_seq %u, inflight %u, missing %u, RESTART/BRINGUP "
           "records %u\n", session, (unsigned long)(GetTickCount() - t0), a.session == session ? "this session" : "NOT this session",
           a.next_seq, a.inflight, missing, found);
    RegCloseKey(k);
    return complete && missing == 0 && found == 1 && end->init_result == 0;
}

/* Ends the session: a bounded wait (read only) until no attempt is in flight, then the driver DISARMs (it deletes the arm and every
 * fault value under its admission lock), then a read-only enumeration verifies that nothing is left. FALSE: residue, or not verified */
static BOOL holdctl_irf_clear(HANDLE h, unsigned __int64 session)
{
    AVB_INITFAULT_ARM a;
    AVB_INITFAULT_CONTROL c;
    HKEY k;
    DWORD t0 = GetTickCount(), i, len;
    LONG st, rc = ERROR_SUCCESS;
    unsigned left = 0;
    BOOL drained = TRUE, enum_ok = FALSE;
    size_t plen = wcslen(AVB_INITFAULT_NAME_PREFIX);

    if (session == 0) {
        return TRUE;   /* the driver accepted no session of this case: nothing of it to remove */
    }
    k = holdctl_irf_key();
    while (k != NULL && holdctl_irf_read_arm(k, &a) && a.session == session && a.inflight != 0) {
        if (GetTickCount() - t0 >= HOLDCTL_IRF_DRAIN_MS) {
            drained = FALSE;
            break;
        }
        Sleep(100);
    }
    st = holdctl_irf_ctl(h, AVB_INITFAULT_OP_DISARM, NULL, &c);
    for (i = 0; k != NULL && i < 4096u; i++) {
        WCHAR name[64];

        len = ARRAYSIZE(name);
        rc = RegEnumValueW(k, i, name, &len, NULL, NULL, NULL, NULL);
        if (rc == ERROR_NO_MORE_ITEMS) {
            enum_ok = TRUE;
            break;
        }
        if (rc == ERROR_MORE_DATA) {
            continue;   /* a longer name: not one of the mechanism's */
        }
        if (rc != ERROR_SUCCESS) {
            break;
        }
        if (_wcsnicmp(name, AVB_INITFAULT_NAME_PREFIX, plen) == 0) {
            left++;
        }
    }
    if (k != NULL) {
        RegCloseKey(k);
    }
    printf("    [EVIDENCE] initialization record session 0x%016llX: drained %d; DISARM ntstatus=0x%08lX inflight at disarm %u, values deleted %u; "
           "fault values left %u (enumeration %s)\n", session, drained, (unsigned long)st, c.inflight_at_op, c.values_deleted, left,
           enum_ok ? "complete" : "NOT complete");
    return st == 0 && drained && enum_ok && left == 0;
}

/* PAUSE_ARMED (#505 2026-12-07): the case's own unused arm across a Pause and Restart of its filter instance without detach, by the trigger
 * of META-004 (IOCTL_FILTER_RESTART_ONE_INSTANCE). The published #505 contract ends an unused arm only by DISARM, by its consumption by the
 * next eligible SET_TIMESTAMP or PHC_OFFSET_ADJUST of this context that reaches its write, by its expiry at arm_timeout_ms (a kernel time
 * source independent of the PHC) or by teardown/cancellation. A Pause without detach keeps the context and is none of these, and the
 * Restart's bring-up re-programs the PHC without such a request: the arm must stay the same unused arm of the same context. The observed
 * parts, each on its own line:
 *   _OBSERVED   the own (epoch, arm) ARMED and unused in a QUERY that returned before the trigger was sent; a deviation is FAIL only when
 *               that QUERY returned before the arm could expire (the rule of PAUSE_ARMED below), otherwise INCONCLUSIVE
 *   _LIFECYCLE  on this context's counters Pause +1, Restart +1, Pause/Restart generation +1, attach +0, detach +0 (tas_lifecycle_outcome),
 *               and the control's epoch unchanged: one Pause and Restart of the same context. Otherwise INCONCLUSIVE, and the lines below
 *               judge nothing
 *   PAUSE_ARMED after the Restart entry was counted (the Pause had ended): the same (epoch, arm) ARMED, holds_completed as at the ARM, no
 *               hold or write marker. Otherwise FAIL when that QUERY returned before the arm could expire (ARM sent after qa0, its expiry
 *               not before qa0 + its timeout), INCONCLUSIVE when it returned later
 *   _RESTART    the same, after the bring-up's end is shown and no further Pause began (tas_restart_stage). The end (2026-12-07): on
 *               every adapter the restart's own initialization record (holdctl_irf_restart_end: RESTART/BRINGUP, result 0, nothing in
 *               flight, in a record-only session armed before the trigger), and on TSN_TAS adapters also the TAS query reading registers
 *               again (it reopens only after a successful bring-up, #350); the TAS query's STATUS_NOT_SUPPORTED elsewhere is no evidence
 *               either way. Not shown: INCONCLUSIVE
 *   _CONSUMED   with _RESTART PASS: the case's own PHC_OFFSET_ADJUST (HOLDCTL_PAUSE_STEP_NS) consumes that arm: STATUS_SUCCESS, the same
 *               (epoch, arm) RELEASED, one hold more, markers armed < hold begin < hold end < write enter < write done. An arm not
 *               consumed is FAIL only when the request returned before the arm could expire; after that a regular expiry before the
 *               request's write decision is not excluded: INCONCLUSIVE. Its physical effect is the CMP lines' subject, not judged here
 *   _CLEANUP    the own arm DISARMed when not consumed, a completed step compensated, then the teardown cases' final verification on the
 *               case's own handle (bound, hardware PHC running, control neither ARMED nor HOLDING). A Restart whose end is not shown, or
 *               a trigger that has not returned, may still act: INCONCLUSIVE_RESTORATION. The Restart reseeds the PHC (META-004 RESEED),
 *               so the PHC is not compared with before, as after the teardown cases' NIC cycle. The case's record-only session is
 *               drained and disarmed first; a fault value left behind is CLEANUP_FAILED
 * User-mode times and the configured timeout establish no driver order. A Pause during an active hold is PAUSE_HOLDING's; S3 and unload are
 * not covered */
#define HOLDCTL_PAUSE_HOLD_MS  400u      /* the consuming request's hold, as HOLD's */
#define HOLDCTL_PAUSE_STEP_NS  1000LL    /* the consuming PHC_OFFSET_ADJUST; compensated in _CLEANUP */

/* The case's own arm, unused: the same (epoch, arm) ARMED, no hold counted since its ARM, no hold or write marker */
static BOOL holdctl_pause_unused(const AVB_DEBUG_PHC_HOLD_REQUEST *own, LONG st, DWORD info, const AVB_DEBUG_PHC_HOLD_REQUEST *q)
{
    return st == 0 && info == sizeof(*q) && q->context_epoch == own->context_epoch && q->arm_id == own->arm_id &&
           q->state == AVB_DEBUG_PHC_HOLD_ARMED && q->holds_completed == own->holds_completed && q->hold_begin_seq == 0 &&
           q->hold_end_seq == 0 && q->phc_write_enter_seq == 0 && q->phc_write_done_seq == 0;
}

static const char *holdctl_pause_judge(const AVB_DEBUG_PHC_HOLD_REQUEST *own, LONG st, DWORD info, const AVB_DEBUG_PHC_HOLD_REQUEST *q,
                                       BOOL before_expiry, const char *when, char *why, size_t bytes)
{
    sprintf_s(why, bytes, "%s: own (epoch, arm) (%llu, %llu) holds %u; QUERY 0x%08lX (%lu bytes) (%llu, %llu) state %u holds %u markers hold %llu..%llu "
              "write %llu..%llu, returned %s the arm could expire: required the same arm ARMED and unused", when, own->context_epoch, own->arm_id,
              own->holds_completed, (unsigned long)st, (unsigned long)info, q->context_epoch, q->arm_id, q->state, q->holds_completed,
              q->hold_begin_seq, q->hold_end_seq, q->phc_write_enter_seq, q->phc_write_done_seq, before_expiry ? "before" : "NOT before");
    if (st != 0 || info != sizeof(*q)) {
        return "INCONCLUSIVE";
    }
    if (holdctl_pause_unused(own, st, info, q)) {
        return "PASS";
    }
    return before_expiry ? "FAIL" : "INCONCLUSIVE";
}

/* #505 PAUSE_ARMED_CLEANUP compensation diagnosis (evidence only: no verdict, no cause). QUERY version 2 on the case's control handle
 * returns the control state and the driver's existing record of the context's last PHC_OFFSET_ADJUST that reached its write decision.
 * A request refused at its first read or validation, or before that handler, publishes no record, so the previous one stays: the
 * record alone does not tell those refusals apart. A V2 sample is its own get_systime call, not the handler's read */
static LONG holdctl_opq(HANDLE h, AVB_DEBUG_PHC_HOLD_REQUEST_V2 *x, DWORD *info);
static const char *holdctl_op_src_name(avb_u32 s);

static BOOL holdctl_comp_query(const char *when, HANDLE h, const AVB_DEBUG_PHC_HOLD_REQUEST *own, AVB_DEBUG_PHC_HOLD_REQUEST_V2 *x)
{
    const AVB_DEBUG_PHC_HOLD_REQUEST *c = &x->hold;
    const AVB_DEBUG_PHC_OP_RECORD *o = &x->op;
    DWORD info = 0;
    LONG st = holdctl_opq(h, x, &info);

    printf("    [EVIDENCE] compensation diagnosis, QUERY version 2 %s: ntstatus=0x%08lX information=%lu (required %u)\n", when, (unsigned long)st,
           (unsigned long)info, (unsigned)sizeof(*x));
    if (st != 0 || info != sizeof(*x)) {
        return FALSE;
    }
    printf("        [EVIDENCE] control: (epoch %llu, arm %llu) state %u holds %u src %u rc %d, markers armed %llu hold %llu..%llu write %llu..%llu; "
           "the case's own (epoch, arm) (%llu, %llu): %s\n", c->context_epoch, c->arm_id, c->state, c->holds_completed, c->phc_source, c->phc_rc,
           c->armed_seq, c->hold_begin_seq, c->hold_end_seq, c->phc_write_enter_seq, c->phc_write_done_seq, own->context_epoch, own->arm_id,
           c->context_epoch == own->context_epoch && c->arm_id == own->arm_id ? "the same" : "NOT the same");
    printf("        [EVIDENCE] last PHC_OFFSET_ADJUST record: marker %llu arm %llu offset %+lld flags 0x%X (wrote %s, re-read %s, stale refused %s); "
           "read source %s rc %d value %llu; target %llu write rc %d; re-reads %u\n", o->op_seq, o->arm_id, (long long)o->offset_ns, o->flags,
           (o->flags & AVB_DEBUG_PHC_OP_WROTE) != 0 ? "yes" : "no", (o->flags & AVB_DEBUG_PHC_OP_REREAD) != 0 ? "yes" : "no",
           (o->flags & AVB_DEBUG_PHC_OP_STALE_REFUSED) != 0 ? "yes" : "no", holdctl_op_src_name(o->read_source), o->read_rc, o->read_value,
           o->target, o->write_rc, o->read_attempts);
    return TRUE;
}

static void holdctl_comp_v2(const char *when, const HOLDCTL_HWREAD *r, const HOLDCTL_PHC_JOB *s)
{
    printf("    [EVIDENCE] compensation diagnosis, V2 %s: ntstatus=0x%08lX information=%lu valid=%d source %s (%u) rc %d value %lld", when,
           (unsigned long)r->st, (unsigned long)r->info, r->ok, holdctl_src_name(r), r->src, r->rc, r->phc);
    if (s->q0 != 0) {
        printf(", QPC [%.1f, %.1f] us from the compensation's send (it returned at %.1f us)\n", holdctl_qpc_ms(s->q0, r->q0) * 1e3,
               holdctl_qpc_ms(s->q0, r->q1) * 1e3, holdctl_qpc_ms(s->q0, s->q1) * 1e3);
    } else {
        printf(" (the compensation was not sent: no QPC reference)\n");
    }
}

static void holdctl_comp_summary(BOOL rb, const AVB_DEBUG_PHC_HOLD_REQUEST_V2 *xb, BOOL ra, const AVB_DEBUG_PHC_HOLD_REQUEST_V2 *xa,
                                 const HOLDCTL_PHC_JOB *s)
{
    printf("    [DIAG] compensation %+lld ns: opened=%d ntstatus=0x%08lX (with an error status the driver's output status is not delivered)",
           (long long)s->offset_ns, s->opened, (unsigned long)s->st);
    if (!rb || !ra) {
        printf("; the record was not read both before and after: no comparison\n");
        return;
    }
    if (xa->op.op_seq != xb->op.op_seq) {
        printf("; a new record was published (marker %llu -> %llu, offset %+lld, flags 0x%X)", xb->op.op_seq, xa->op.op_seq,
               (long long)xa->op.offset_ns, xa->op.flags);
    } else {
        printf("; no new record (marker %llu stays, offset %+lld)", xb->op.op_seq, (long long)xb->op.offset_ns);
    }
    printf("; control holds %u -> %u, state %u -> %u (evidence only: no refusal branch is assigned from these samples)\n",
           xb->hold.holds_completed, xa->hold.holds_completed, xb->hold.state, xa->hold.state);
}

static void holdctl_pause_armed(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    static const char *const rest[] = { "PAUSE_ARMED_LIFECYCLE", "PAUSE_ARMED", "PAUSE_ARMED_RESTART", "PAUSE_ARMED_CONSUMED" };
    AVB_DEBUG_PHC_HOLD_REQUEST a, q0, qp, qr, qc, d;
    AVB_DRIVER_STATISTICS before, now;
    TAS_LIFECYCLE_EVIDENCE le;
    TAS_LIFECYCLE_OUTCOME outcome = TAS_LIFECYCLE_NOT_TRIGGERED;
    TAS_RESTART_STAGE stage = TAS_RESTART_NOT_SHOWN;
    META_RESTART_JOB job;
    const META_RESTART_JOB *done = NULL;
    OWNED_WORKER trigger;
    HOLDCTL_PHC_JOB step;
    HOLDCTL_CYCLE c;
    QUERY_READ tq;
    DEVINST inst = 0;
    HANDLE h;
    LARGE_INTEGER f;
    LONG st0, stp = (LONG)AVB_NTSTATUS_UNAVAILABLE, str = (LONG)AVB_NTSTATUS_UNAVAILABLE, stc = (LONG)AVB_NTSTATUS_UNAVAILABLE, std;
    DWORD i0 = 0, ip = 0, ir = 0, ic = 0, info = 0, t0;
    LONGLONG qa0 = 0, expiry, qo1 = 0, qp1 = 0, qr1 = 0, qs1 = 0, qt0 = 0;
    BOOL lifecycle = FALSE, unused_after = FALSE, stepped = FALSE, consumed = FALSE, trigger_open = FALSE, open_op, rec_end = FALSE, irf_ok;
    unsigned __int64 irf = 0;
    AVB_INITFAULT_RECORD rend;
    const char *tag;
    char why[900], when[300];

    printf("\n  --- PAUSE_ARMED: the case's own unused arm across a Pause and Restart of its filter instance, no detach ---\n");
    ZeroMemory(&rend, sizeof(rend));
    ZeroMemory(&c, sizeof(c));
    c.h = INVALID_HANDLE_VALUE;
    ZeroMemory(&qp, sizeof(qp));
    ZeroMemory(&qr, sizeof(qr));
    ZeroMemory(&qc, sizeof(qc));
    ZeroMemory(&trigger, sizeof(trigger));
    if (!holdctl_teardown_setup("PAUSE_ARMED_OBSERVED", index, id, HOLDCTL_PAUSE_HOLD_MS, AVB_DEBUG_PHC_HOLD_MAX_ARM_TIMEOUT_MS, &inst, &h, &a, &qa0)) {
        holdctl_lines(rest, 4, "INCONCLUSIVE", index, id, "the case's own arm is not established (see PAUSE_ARMED_OBSERVED): not exercised (never PASS)");
        verdict("INCONCLUSIVE", "PAUSE_ARMED_CLEANUP", index, id->device_id, "no arm of this case and no trigger: nothing of it to verify (never PASS)");
        return;
    }
    QueryPerformanceFrequency(&f);
    expiry = qa0 + (LONGLONG)AVB_DEBUG_PHC_HOLD_MAX_ARM_TIMEOUT_MS * f.QuadPart / 1000;
    st0 = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q0, &i0);
    qo1 = holdctl_qpc();
    holdctl_print("QUERY immediately before the trigger", st0, i0, &q0);
    tag = holdctl_pause_judge(&a, st0, i0, &q0, qo1 < expiry, "before the trigger", why, sizeof(why));
    verdict(tag, "PAUSE_ARMED_OBSERVED", index, id->device_id, why);

    /* The trigger: the one filter instance of this adapter, Pause and Restart scheduled (#364); its returning is no evidence */
    ZeroMemory(&job, sizeof(job));
    job.luid = id->net_luid;
    if (!holdctl_pause_unused(&a, st0, i0, &q0) || meta_find_instance(h, id->net_luid, &job) != TAS_INSTANCE_FOUND || !read_stats(h, &before)) {
        holdctl_lines(rest, 4, "INCONCLUSIVE", index, id, "the restart was not triggered: the own arm was not observed unused, or no single filter "
                      "instance of this adapter, or no statistics (never PASS)");
    } else {
        printf("    [EVIDENCE] PAUSE_ARMED trigger: pause=%llu restart=%llu gen=%llu attach=%llu detach=%llu\n", before.FilterPauseCount,
               before.FilterRestartCount, before.PauseRestartGeneration, before.FilterAttachCount, before.FilterDetachCount);
        (void)holdctl_irf_arm(h, id->net_luid, &irf);   /* before the trigger: the restart's attempt is then recorded */
        qt0 = holdctl_qpc();
        trigger_open = owned_worker_start(&trigger, meta_restart_worker, &job, sizeof(job));
        if (trigger_open) {
            (void)owned_worker_wait(&trigger, META_RESTART_IOCTL_MS);
            done = (const META_RESTART_JOB *)owned_worker_result(&trigger);
            trigger_open = done == NULL || (done->opened && NT_SUCCESS(done->st));   /* refused or not sent: nothing was scheduled */
        }
        printf("    [EVIDENCE] IOCTL_FILTER_RESTART_ONE_INSTANCE: returned=%d opened=%d ntstatus=0x%08lX (no evidence of a restart)\n", done != NULL,
               done != NULL && done->opened, (unsigned long)(done != NULL ? done->st : (LONG)AVB_NTSTATUS_UNAVAILABLE));
        t0 = GetTickCount();
        ZeroMemory(&le, sizeof(le));
        now = before;
        while (trigger_open && GetTickCount() - t0 < META_RESTART_BOUND_MS) {
            if (read_stats(h, &now)) {
                tas_lifecycle_evidence(&before, &now, FALSE, &le);
                outcome = tas_lifecycle_outcome(&le);
                if (outcome != TAS_LIFECYCLE_NOT_TRIGGERED && outcome != TAS_LIFECYCLE_PAUSE_ONLY) {
                    break;
                }
            }
            Sleep(20);
        }
        stp = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &qp, &ip);
        qp1 = holdctl_qpc();
        holdctl_print("QUERY after the Restart entry was counted", stp, ip, &qp);
        lifecycle = outcome == TAS_LIFECYCLE_RESTART_ENTERED && stp == 0 && ip == sizeof(qp) && qp.context_epoch == a.context_epoch;
        sprintf_s(why, sizeof(why), "after %lu ms: pause%+lld restart%+lld gen%+lld attach%+lld detach%+lld (outcome %d), control epoch %llu -> %llu: %s",
                  (unsigned long)(GetTickCount() - t0), le.pause_delta, le.restart_delta, le.generation_delta, le.attach_delta, le.detach_delta,
                  outcome, a.context_epoch, qp.context_epoch, lifecycle ? "one Pause and Restart of the same context, no detach" :
                  "one Pause and Restart of the same context is not established: the lines below judge nothing");
        verdict(lifecycle ? "PASS" : "INCONCLUSIVE", "PAUSE_ARMED_LIFECYCLE", index, id->device_id, why);
        if (!lifecycle) {
            holdctl_lines(rest + 1, 3, "INCONCLUSIVE", index, id, "no Pause and Restart of the same context established (see PAUSE_ARMED_LIFECYCLE): not "
                          "exercised (never PASS)");
        } else {
            tag = holdctl_pause_judge(&a, stp, ip, &qp, qp1 < expiry, "after the Restart entry was counted (the Pause had ended)", why, sizeof(why));
            verdict(tag, "PAUSE_ARMED", index, id->device_id, why);

            /* _RESTART: the bring-up's end - the restart's initialization record on every adapter, and on TSN_TAS adapters also the
             * TAS query reading registers again */
            t0 = GetTickCount();
            do {
                query(h, &tq);
                if (!query_readable(&tq) && tq.status != (LONG)STATUS_NOT_SUPPORTED) {
                    Sleep(50);
                }
            } while (!query_readable(&tq) && tq.status != (LONG)STATUS_NOT_SUPPORTED && GetTickCount() - t0 < META_RESTART_BOUND_MS);
            rec_end = holdctl_irf_restart_end(irf, META_RESTART_BOUND_MS, qt0, &rend);
            str = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &qr, &ir);
            qr1 = holdctl_qpc();
            holdctl_print("QUERY after the bring-up's end was looked for", str, ir, &qr);
            if (read_stats(h, &now)) {
                tas_lifecycle_evidence(&before, &now, FALSE, &le);
                outcome = tas_lifecycle_outcome(&le);   /* after the judged queries: a Pause that began since then is not missed */
            } else {
                outcome = TAS_LIFECYCLE_NOT_TRIGGERED;
            }
            /* the end evidence in the place of the helper's register read: the record always, the TAS query where it is served */
            stage = tas_restart_stage(TRUE, outcome == TAS_LIFECYCLE_RESTART_ENTERED, str == 0 && ir == sizeof(qr) && qr.context_epoch == a.context_epoch,
                                      rec_end && (query_readable(&tq) || tq.status == (LONG)STATUS_NOT_SUPPORTED));
            if (stage == TAS_RESTART_COMPLETED) {
                sprintf_s(when, sizeof(when), "after the bring-up's end was shown (initialization record RESTART/BRINGUP result 0, exit %.1f ms after "
                          "the trigger; TAS query %s)", holdctl_qpc_ms(qt0, rend.qpc_exit), query_readable(&tq) ? "hw_read READ" :
                          "not served on this adapter");
                tag = holdctl_pause_judge(&a, str, ir, &qr, qr1 < expiry, when, why, sizeof(why));
                unused_after = strcmp(tag, "PASS") == 0;
                verdict(tag, "PAUSE_ARMED_RESTART", index, id->device_id, why);
            } else {
                sprintf_s(why, sizeof(why), "the bring-up's end is not shown: initialization record %s, TAS query 0x%08lX hw_read %u (%s), statistics "
                          "outcome %d: the bring-up may still run (never PASS)", rec_end ? "RESTART/BRINGUP result 0" : "NOT shown",
                          (unsigned long)tq.status, tq.q.hw_read, query_readable(&tq) ? "READ" : (tq.status == (LONG)STATUS_NOT_SUPPORTED ?
                          "not served on this adapter" : "not readable within the bound"), outcome);
                verdict("INCONCLUSIVE", "PAUSE_ARMED_RESTART", index, id->device_id, why);
            }

            /* _CONSUMED: the case's own request consumes that arm (synchronous: the hold, then its real write) */
            if (!unused_after) {
                verdict("INCONCLUSIVE", "PAUSE_ARMED_CONSUMED", index, id->device_id, "the arm was not shown unused after the bring-up's end (see "
                        "PAUSE_ARMED_RESTART): no request of this case is sent (never PASS)");
            } else {
                stepped = holdctl_step(id->net_luid, HOLDCTL_PAUSE_STEP_NS, &step);
                qs1 = holdctl_qpc();   /* the request has returned: its write decision, and any consumption, lie before this */
                stc = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &qc, &ic);
                holdctl_print("QUERY after the case's own PHC_OFFSET_ADJUST", stc, ic, &qc);
                consumed = qc.context_epoch == a.context_epoch && qc.arm_id == a.arm_id && qc.state == AVB_DEBUG_PHC_HOLD_RELEASED &&
                           qc.holds_completed == a.holds_completed + 1u;
                sprintf_s(why, sizeof(why), "PHC_OFFSET_ADJUST %+lld ns opened=%d ntstatus=0x%08lX, returned %s the arm could expire; QUERY 0x%08lX "
                          "(%llu, %llu) state %u holds %u -> %u, markers armed %llu hold %llu..%llu write %llu..%llu: required STATUS_SUCCESS, the own "
                          "arm RELEASED, one hold more and the markers in this order; an arm not consumed is FAIL only when the request returned before "
                          "it could expire", (long long)HOLDCTL_PAUSE_STEP_NS, step.opened, (unsigned long)step.st, qs1 < expiry ? "before" : "NOT before",
                          (unsigned long)stc, qc.context_epoch, qc.arm_id, qc.state, a.holds_completed, qc.holds_completed, qc.armed_seq,
                          qc.hold_begin_seq, qc.hold_end_seq, qc.phc_write_enter_seq, qc.phc_write_done_seq);
                if (stc != 0 || ic != sizeof(qc)) {
                    tag = "INCONCLUSIVE";
                } else if (consumed) {
                    tag = stepped && qc.armed_seq < qc.hold_begin_seq && qc.hold_begin_seq < qc.hold_end_seq && qc.hold_end_seq < qc.phc_write_enter_seq &&
                          qc.phc_write_enter_seq < qc.phc_write_done_seq ? "PASS" : "FAIL";
                } else {
                    tag = qs1 < expiry ? "FAIL" : "INCONCLUSIVE";   /* later, a regular expiry before the write decision is not excluded */
                }
                verdict(tag, "PAUSE_ARMED_CONSUMED", index, id->device_id, why);
            }
        }
    }

    /* _CLEANUP: the case's record-only session, its own arm, its own step, then the final verification on its own handle */
    irf_ok = holdctl_irf_clear(h, irf);
    if (!stepped) {
        std = holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);   /* the case's own arm; DISARM acts on an unused arm only */
        holdctl_print("DISARM of the case's own arm", std, info, &d);
    } else {
        /* #505: the compensation unchanged; around it, read-only evidence of its own arm, the control and the request record (no verdict) */
        AVB_DEBUG_PHC_HOLD_REQUEST_V2 xb, xa;
        HOLDCTL_HWREAD vb, va;
        BOOL rb, ra, comp;

        rb = holdctl_comp_query("before the compensation", h, &a, &xb);
        holdctl_hwread(h, &vb);
        comp = holdctl_step(id->net_luid, -HOLDCTL_PAUSE_STEP_NS, &step);
        holdctl_hwread(h, &va);
        ra = holdctl_comp_query("after the compensation", h, &a, &xa);
        holdctl_comp_v2("immediately before", &vb, &step);
        holdctl_comp_v2("immediately after", &va, &step);
        holdctl_comp_summary(rb, &xb, ra, &xa, &step);
        if (!comp) {
            CloseHandle(h);
            verdict("CLEANUP_FAILED", "PAUSE_ARMED_CLEANUP", index, id->device_id, "the compensation of the case's own PHC_OFFSET_ADJUST did not "
                    "complete: its step stays in the PHC");
            return;
        }
    }
    (void)owned_worker_wait(&trigger, 0);   /* an end since the bounded wait above is collected */
    open_op = trigger_open && (owned_worker_result(&trigger) == NULL || (lifecycle && stage != TAS_RESTART_COMPLETED));
    if (open_op) {
        printf("    [EVIDENCE] PAUSE_ARMED_CLEANUP: the trigger has not returned, or the Restart's end is not shown: the restart is an operation of "
               "this case that may still act, reported below as still running\n");
    }
    if (!owned_worker_release(&trigger) && trigger.state == OWNED_WORKER_RUNNING) {
        printf("    [EVIDENCE] the trigger's worker is left running: its handle and storage stay valid until the process ends\n");
    }
    if (!irf_ok) {
        CloseHandle(h);
        verdict("CLEANUP_FAILED", "PAUSE_ARMED_CLEANUP", index, id->device_id, "the case's record-only initialization session was not removed (see "
                "the evidence line): a fault value of this case may be left under the driver's Parameters key until its expiry");
        return;
    }
    c.ran = TRUE;
    c.disabled = TRUE;
    c.enabled = TRUE;
    c.h = h;   /* no NIC cycle in this case: the teardown cases' final verification on the case's own bound handle (closed there) */
    holdctl_teardown_final("PAUSE_ARMED_CLEANUP", index, id, &c, open_op);
}

/* PAUSE_HOLDING (#505 2026-12-07): a Pause and Restart of the filter instance, without detach, while the case's own hold is active. The
 * case's own arm (hold AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS) is consumed by its own PHC_OFFSET_ADJUST (HOLDCTL_PAUSE_STEP_NS) on the worker's own
 * bound handle; control and statistics run on the case's own bound handle, and the META-004 trigger on the trigger worker's own one. The
 * published #505 contract ends an active hold by its bounded wait, after which the held request performs its real operation and returns
 * its real result, or at teardown/cancellation by draining or releasing it. A Pause without detach is neither: the hold is expected to
 * run its course on the same context; the Pause is treated neither as a cancellation nor as a context release. The observed parts, each
 * on its own line:
 *   _OBSERVED   HOLDING of the own (epoch, arm) in a QUERY while the request is held. Not seen within 3000 ms: INCONCLUSIVE, no trigger
 *   _LIFECYCLE  as PAUSE_ARMED_LIFECYCLE: Pause +1, Restart +1, Pause/Restart generation +1, attach +0, detach +0, the epoch unchanged
 *   _OVERLAP    the Pause began during that same hold: the own (epoch, arm) HOLDING with hold begin B in a QUERY that returned before the
 *               statistics read preceding the trigger, and again - the same (epoch, arm), the same hold begin B, no hold end - in a QUERY
 *               sent after a statistics read that counted the Pause (+1). An arm is held once, so HOLDING at both ends brackets the
 *               Pause's entry (FilterPause counts on entry). Otherwise INCONCLUSIVE: not established (never PASS)
 *   _WORKER     the held request's end observed within its bound; its real result is printed. Not returned: FAIL, a waiter is left
 *   _RESOURCES  the request's own handle closed, its thread handle and storage freed
 *   PAUSE_HOLDING  after the request returned: the same (epoch, arm) RELEASED with hold begin B, one hold more, source PHC_OFFSET_ADJUST,
 *               held at least 90 % of its hold (the rule of HOLD: not ended early), and its end recorded as the request's real result -
 *               STATUS_SUCCESS with rc 0 and hold end < write enter < write done, or another result with rc != 0 and either no write
 *               marker or the write markers in that order. STATUS_SUCCESS itself is not required. A deviation is FAIL: it is the case's
 *               own hold, whether or not the overlap was shown. PASS needs _LIFECYCLE and _OVERLAP, otherwise INCONCLUSIVE
 *   _CLEANUP    only once the request has returned: the own arm DISARMed (DISARM acts on an unused arm only); a completed own step is
 *               compensated only when no Restart of this case was scheduled - the Restart's bring-up reseeds the PHC and its order
 *               against the held write is not observed here, so a compensation could add a step instead of removing one; then the
 *               final verification on the case's own handle (bound, hardware PHC running, control neither ARMED nor HOLDING). A request
 *               still running, a trigger that has not returned or a Restart whose end is not shown (as PAUSE_ARMED_RESTART: the
 *               restart's initialization record on every adapter, the TAS query too on TSN_TAS adapters): INCONCLUSIVE_RESTORATION; a
 *               request still running keeps its handle and storage until the process ends. The case's record-only session (armed
 *               before its request) is drained and disarmed first; a fault value left behind is CLEANUP_FAILED
 * User-mode times and the configured hold establish no driver order. S3 and unload are not covered */
static void holdctl_pause_holding(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    static const char *const rest[] = { "PAUSE_HOLDING_LIFECYCLE", "PAUSE_HOLDING_OVERLAP", "PAUSE_HOLDING_WORKER", "PAUSE_HOLDING_RESOURCES",
                                        "PAUSE_HOLDING" };
    AVB_DEBUG_PHC_HOLD_REQUEST a, q1, q2, q3, qf, d;
    AVB_DRIVER_STATISTICS before, now;
    TAS_LIFECYCLE_EVIDENCE le;
    TAS_LIFECYCLE_OUTCOME outcome = TAS_LIFECYCLE_NOT_TRIGGERED;
    TAS_RESTART_STAGE stage = TAS_RESTART_NOT_SHOWN;
    META_RESTART_JOB job;
    const META_RESTART_JOB *tdone;
    OWNED_WORKER held, trigger;
    HOLDCTL_PHC_JOB start, res, comp;
    HOLDCTL_CYCLE c;
    QUERY_READ tq;
    DEVINST inst = 0;
    HANDLE h;
    LONG st1 = (LONG)AVB_NTSTATUS_UNAVAILABLE, st2 = (LONG)AVB_NTSTATUS_UNAVAILABLE, st3 = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    LONG stf = (LONG)AVB_NTSTATUS_UNAVAILABLE, std;
    DWORD i1 = 0, i2 = 0, i3 = 0, iq = 0, info = 0, t0, tp = 0;
    LONGLONG qa0 = 0;
    BOOL started, seen = FALSE, sent = FALSE, scheduled = FALSE, counted = FALSE, overlap = FALSE, lifecycle = FALSE, done = FALSE;
    BOOL released = FALSE, success, wrote, nowrite, ok, open_op, rec_end = FALSE, irf_ok;
    unsigned __int64 irf = 0;
    AVB_INITFAULT_RECORD rend;
    LONGLONG qt0 = 0;
    const char *tag;
    char why[900];

    printf("\n  --- PAUSE_HOLDING: a Pause and Restart of the filter instance, no detach, during the case's own active hold ---\n");
    ZeroMemory(&rend, sizeof(rend));
    ZeroMemory(&c, sizeof(c));
    c.h = INVALID_HANDLE_VALUE;
    ZeroMemory(&held, sizeof(held));
    ZeroMemory(&trigger, sizeof(trigger));
    ZeroMemory(&q1, sizeof(q1));
    ZeroMemory(&q2, sizeof(q2));
    ZeroMemory(&q3, sizeof(q3));
    ZeroMemory(&qf, sizeof(qf));
    ZeroMemory(&res, sizeof(res));
    ZeroMemory(&le, sizeof(le));
    if (!holdctl_teardown_setup("PAUSE_HOLDING_OBSERVED", index, id, AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &inst, &h, &a, &qa0)) {
        holdctl_lines(rest, 5, "INCONCLUSIVE", index, id, "the case's own arm is not established (see PAUSE_HOLDING_OBSERVED): not exercised (never PASS)");
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_CLEANUP", index, id->device_id, "no arm, request or trigger of this case: nothing of it to verify (never "
                "PASS)");
        return;
    }
    ZeroMemory(&job, sizeof(job));
    job.luid = id->net_luid;
    if (meta_find_instance(h, id->net_luid, &job) != TAS_INSTANCE_FOUND) {   /* before the request: the hold's time is the trigger's */
        std = holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);   /* the case's own unused arm */
        holdctl_print("DISARM of the case's own arm", std, info, &d);
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_OBSERVED", index, id->device_id, "no single filter instance of this adapter: no Pause can be triggered, so "
                "no request of this case is sent (never PASS)");
        holdctl_lines(rest, 5, "INCONCLUSIVE", index, id, "no single filter instance of this adapter (see PAUSE_HOLDING_OBSERVED): not exercised (never "
                      "PASS)");
        c.ran = TRUE;
        c.disabled = TRUE;
        c.enabled = TRUE;
        c.h = h;
        holdctl_teardown_final("PAUSE_HOLDING_CLEANUP", index, id, &c, FALSE);
        return;
    }

    /* the record-only session before the request: nothing is added within the hold */
    (void)holdctl_irf_arm(h, id->net_luid, &irf);

    /* _OBSERVED: the case's own request held under its own arm */
    ZeroMemory(&start, sizeof(start));
    start.luid = id->net_luid;
    start.offset_ns = HOLDCTL_PAUSE_STEP_NS;
    started = owned_worker_start(&held, holdctl_phc_worker, &start, sizeof(start));
    t0 = GetTickCount();
    while (started && GetTickCount() - t0 < HOLDCTL_HOLDING_MS) {
        st1 = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q1, &i1);
        if (st1 == 0 && i1 == sizeof(q1) && q1.state == AVB_DEBUG_PHC_HOLD_HOLDING) {
            seen = q1.context_epoch == a.context_epoch && q1.arm_id == a.arm_id && q1.hold_begin_seq != 0 && q1.hold_end_seq == 0;
            break;
        }
        Sleep(2);
    }
    holdctl_print("QUERY at the end of the HOLDING poll", st1, i1, &q1);

    /* The trigger only while the own hold is shown; the bracket: q1 HOLDING, then the statistics before (Pause +0), the trigger, a
     * statistics read that counts the Pause, then q2 at once */
    if (seen && read_stats(h, &before)) {
        printf("    [EVIDENCE] PAUSE_HOLDING trigger: pause=%llu restart=%llu gen=%llu attach=%llu detach=%llu\n", before.FilterPauseCount,
               before.FilterRestartCount, before.PauseRestartGeneration, before.FilterAttachCount, before.FilterDetachCount);
        qt0 = holdctl_qpc();
        sent = owned_worker_start(&trigger, meta_restart_worker, &job, sizeof(job));
        scheduled = sent;
        t0 = GetTickCount();
        now = before;
        while (scheduled && GetTickCount() - t0 < META_RESTART_BOUND_MS) {
            if (read_stats(h, &now)) {
                tas_lifecycle_evidence(&before, &now, FALSE, &le);
                if (le.pause_delta != 0) {
                    counted = le.pause_delta == 1;
                    break;
                }
            }
            if (owned_worker_wait(&trigger, 0) != OWNED_WORKER_RUNNING) {
                tdone = (const META_RESTART_JOB *)owned_worker_result(&trigger);
                scheduled = tdone == NULL || (tdone->opened && NT_SUCCESS(tdone->st));   /* refused or not sent: nothing was scheduled */
            }
            Sleep(1);
        }
        st2 = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q2, &i2);   /* immediately after the read that counted the Pause */
        tp = GetTickCount() - t0;
        holdctl_print("QUERY immediately after the Pause was counted", st2, i2, &q2);
        overlap = counted && st2 == 0 && i2 == sizeof(q2) && q2.context_epoch == a.context_epoch && q2.arm_id == a.arm_id &&
                  q2.state == AVB_DEBUG_PHC_HOLD_HOLDING && q2.hold_begin_seq == q1.hold_begin_seq && q2.hold_end_seq == 0;
        while (scheduled && counted && GetTickCount() - t0 < META_RESTART_BOUND_MS) {
            if (read_stats(h, &now)) {
                tas_lifecycle_evidence(&before, &now, FALSE, &le);
                outcome = tas_lifecycle_outcome(&le);
                if (outcome != TAS_LIFECYCLE_NOT_TRIGGERED && outcome != TAS_LIFECYCLE_PAUSE_ONLY) {
                    break;
                }
            }
            Sleep(20);
        }
        outcome = tas_lifecycle_outcome(&le);
        st3 = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q3, &i3);
        holdctl_print("QUERY after the Restart entry was looked for", st3, i3, &q3);
        printf("    [EVIDENCE] PAUSE_HOLDING: the Pause counted after %lu ms; at the QUERY after the Restart entry the own hold was %s (evidence only)\n",
               (unsigned long)tp, st3 == 0 && q3.arm_id == a.arm_id && q3.state == AVB_DEBUG_PHC_HOLD_HOLDING &&
               q3.hold_begin_seq == q1.hold_begin_seq ? "still HOLDING" : "no longer HOLDING (or not read)");
        lifecycle = outcome == TAS_LIFECYCLE_RESTART_ENTERED && st3 == 0 && i3 == sizeof(q3) && q3.context_epoch == a.context_epoch;
    }

    if (!started) {
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_OBSERVED", index, id->device_id, "the request worker could not be started: no hold to observe");
    } else if (seen) {
        sprintf_s(why, sizeof(why), "HOLDING of the own (epoch, arm) (%llu, %llu), hold begin %llu, on the control handle while the own PHC_OFFSET_ADJUST "
                  "%+lld ns is held", a.context_epoch, a.arm_id, q1.hold_begin_seq, (long long)HOLDCTL_PAUSE_STEP_NS);
        verdict("PASS", "PAUSE_HOLDING_OBSERVED", index, id->device_id, why);
    } else {
        sprintf_s(why, sizeof(why), "HOLDING of the own (epoch, arm) (%llu, %llu) not observed within 3000 ms (last QUERY 0x%08lX (%llu, %llu) state %u): "
                  "no trigger is sent", a.context_epoch, a.arm_id, (unsigned long)st1, q1.context_epoch, q1.arm_id, q1.state);
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_OBSERVED", index, id->device_id, why);
    }
    if (!sent) {
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_LIFECYCLE", index, id->device_id, "no trigger was sent: the own hold was not observed, no statistics, or "
                "the trigger worker could not be started (never PASS)");
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_OVERLAP", index, id->device_id, "no trigger was sent (never PASS)");
    } else {
        sprintf_s(why, sizeof(why), "pause%+lld restart%+lld gen%+lld attach%+lld detach%+lld (outcome %d), control epoch %llu -> %llu: %s", le.pause_delta,
                  le.restart_delta, le.generation_delta, le.attach_delta, le.detach_delta, outcome, a.context_epoch, q3.context_epoch,
                  lifecycle ? "one Pause and Restart of the same context, no detach" : "one Pause and Restart of the same context is not established");
        verdict(lifecycle ? "PASS" : "INCONCLUSIVE", "PAUSE_HOLDING_LIFECYCLE", index, id->device_id, why);
        sprintf_s(why, sizeof(why), "own (epoch, arm) (%llu, %llu) HOLDING with hold begin %llu before the statistics read before the trigger; Pause %s "
                  "after %lu ms; the QUERY after that read 0x%08lX (%llu, %llu) state %u hold %llu..%llu: %s", a.context_epoch, a.arm_id,
                  q1.hold_begin_seq, counted ? "counted +1" : "NOT counted once", (unsigned long)tp, (unsigned long)st2, q2.context_epoch, q2.arm_id,
                  q2.state, q2.hold_begin_seq, q2.hold_end_seq, overlap ? "the Pause's entry lies within the same active hold" :
                  "the Pause within the same active hold is not established (never PASS)");
        verdict(overlap ? "PASS" : "INCONCLUSIVE", "PAUSE_HOLDING_OVERLAP", index, id->device_id, why);
    }

    /* _WORKER, _RESOURCES: the held request's end, then its own handle and storage */
    if (started) {
        if (owned_worker_wait(&held, HOLDCTL_WORKER_MS) == OWNED_WORKER_RUNNING) {
            printf("    [EVIDENCE] the held request did not return within %u ms; waiting up to %u ms more\n", HOLDCTL_WORKER_MS, HOLDCTL_SETTLE_MS);
            (void)owned_worker_wait(&held, HOLDCTL_SETTLE_MS);
        }
        if (owned_worker_result(&held) != NULL) {
            res = *(const HOLDCTL_PHC_JOB *)owned_worker_result(&held);   /* its end is observed: the copy outlives the release below */
            done = TRUE;
            released = res.closed && owned_worker_release(&held);
        }
    }
    if (!started) {
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_WORKER", index, id->device_id, "the request worker could not be started");
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_RESOURCES", index, id->device_id, "the request worker could not be started");
    } else if (!done) {
        sprintf_s(why, sizeof(why), "the held request did not return within %u ms: a waiter is left", HOLDCTL_WORKER_MS + HOLDCTL_SETTLE_MS);
        verdict("FAIL", "PAUSE_HOLDING_WORKER", index, id->device_id, why);
        verdict("INCONCLUSIVE", "PAUSE_HOLDING_RESOURCES", index, id->device_id, "the request has not returned: its handle and storage stay owned until the "
                "process ends");
    } else {
        sprintf_s(why, sizeof(why), "the held request's end was observed: opened=%d ntstatus=0x%08lX status=0x%X after %lu ms (the result is printed, not "
                  "judged here)", res.opened, (unsigned long)res.st, res.status, (unsigned long)res.ms);
        verdict("PASS", "PAUSE_HOLDING_WORKER", index, id->device_id, why);
        sprintf_s(why, sizeof(why), "own handle closed=%d, thread handle and storage freed=%d", res.closed, released);
        verdict(released ? "PASS" : "FAIL", "PAUSE_HOLDING_RESOURCES", index, id->device_id, why);
    }

    /* The bring-up's end (TSN_TAS adapters only), then the control as it is now */
    if (lifecycle) {
        t0 = GetTickCount();
        do {
            query(h, &tq);
            if (!query_readable(&tq) && tq.status != (LONG)STATUS_NOT_SUPPORTED) {
                Sleep(50);
            }
        } while (!query_readable(&tq) && tq.status != (LONG)STATUS_NOT_SUPPORTED && GetTickCount() - t0 < META_RESTART_BOUND_MS);
        printf("    [EVIDENCE] TAS query after the Restart entry: 0x%08lX hw_read %u (%s)\n", (unsigned long)tq.status, tq.q.hw_read,
               query_readable(&tq) ? "READ" : (tq.status == (LONG)STATUS_NOT_SUPPORTED ? "not served on this adapter" :
               "not readable within the bound"));
        rec_end = holdctl_irf_restart_end(irf, META_RESTART_BOUND_MS, qt0, &rend);
        if (done) {
            printf("    [EVIDENCE] PAUSE_HOLDING, QPC ms from the trigger (evidence only, no order claim): held request sent %.1f, returned %.1f; "
                   "restart initialization record enter %.1f, exit %.1f\n", holdctl_qpc_ms(qt0, res.q0), holdctl_qpc_ms(qt0, res.q1),
                   rec_end ? holdctl_qpc_ms(qt0, rend.qpc_enter) : -1.0, rec_end ? holdctl_qpc_ms(qt0, rend.qpc_exit) : -1.0);
        }
    }
    stf = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &qf, &iq);
    holdctl_print("QUERY after the held request returned", stf, iq, &qf);
    if (lifecycle) {
        if (read_stats(h, &now)) {
            tas_lifecycle_evidence(&before, &now, FALSE, &le);
            outcome = tas_lifecycle_outcome(&le);   /* after the judged queries: a Pause that began since then is not missed */
        } else {
            outcome = TAS_LIFECYCLE_NOT_TRIGGERED;
        }
        /* the end evidence in the place of the helper's register read, as PAUSE_ARMED_RESTART */
        stage = tas_restart_stage(TRUE, outcome == TAS_LIFECYCLE_RESTART_ENTERED, stf == 0 && iq == sizeof(qf) && qf.context_epoch == a.context_epoch,
                                  rec_end && (query_readable(&tq) || tq.status == (LONG)STATUS_NOT_SUPPORTED));
        printf("    [EVIDENCE] PAUSE_HOLDING: the Restart's end %s (initialization record %s, TAS query %s)\n", stage == TAS_RESTART_COMPLETED ?
               "is shown" : "is NOT shown", rec_end ? "RESTART/BRINGUP result 0" : "NOT shown", query_readable(&tq) ? "READ" :
               (tq.status == (LONG)STATUS_NOT_SUPPORTED ? "not served" : "not readable"));
    }

    /* PAUSE_HOLDING: the own hold's end against the contract, with the request's real result */
    success = res.opened && res.st == 0;
    wrote = qf.phc_write_done_seq != 0 && qf.hold_end_seq < qf.phc_write_enter_seq && qf.phc_write_enter_seq < qf.phc_write_done_seq;
    nowrite = qf.phc_write_enter_seq == 0 && qf.phc_write_done_seq == 0;
    sprintf_s(why, sizeof(why), "request opened=%d ntstatus=0x%08lX; QUERY 0x%08lX (%llu, %llu) state %u holds %u (at ARM %u) src %u rc %d, hold %llu..%llu "
              "(begin while held %llu) %u us, write %llu..%llu: required RELEASED, the same hold, one hold more, PHC_OFFSET_ADJUST, >= %u us and the "
              "end as the real result (STATUS_SUCCESS: rc 0 and the write after the hold; otherwise rc != 0 and no write or the write after the "
              "hold); Pause within the hold %s, lifecycle %s", res.opened, (unsigned long)res.st, (unsigned long)stf, qf.context_epoch, qf.arm_id,
              qf.state, qf.holds_completed, a.holds_completed, qf.phc_source, qf.phc_rc, qf.hold_begin_seq, qf.hold_end_seq, q1.hold_begin_seq,
              qf.hold_elapsed_us, qf.phc_write_enter_seq, qf.phc_write_done_seq, AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS * 900u,
              overlap ? "shown" : "NOT shown", lifecycle ? "shown" : "NOT shown");
    if (!seen) {
        verdict("INCONCLUSIVE", "PAUSE_HOLDING", index, id->device_id, "the own hold was not observed (see PAUSE_HOLDING_OBSERVED): nothing of it to judge "
                "(never PASS)");
    } else if (!done) {
        verdict("INCONCLUSIVE", "PAUSE_HOLDING", index, id->device_id, "the held request has not returned (see PAUSE_HOLDING_WORKER): its end is not "
                "established (never PASS)");
    } else if (stf != 0 || iq != sizeof(qf) || qf.context_epoch != a.context_epoch) {
        verdict("INCONCLUSIVE", "PAUSE_HOLDING", index, id->device_id, why);   /* not read, or another context: the own hold's end not readable */
    } else {
        ok = qf.arm_id == a.arm_id && qf.state == AVB_DEBUG_PHC_HOLD_RELEASED && qf.hold_begin_seq == q1.hold_begin_seq &&
             qf.hold_end_seq > qf.hold_begin_seq && qf.holds_completed == a.holds_completed + 1u &&
             qf.phc_source == AVB_DEBUG_PHC_HOLD_SRC_PHC_OFFSET_ADJUST && qf.hold_elapsed_us >= AVB_DEBUG_PHC_HOLD_MAX_HOLD_MS * 900u &&
             (success ? (qf.phc_rc == 0 && wrote) : (res.opened && qf.phc_rc != 0 && (nowrite || wrote)));
        verdict(!ok ? "FAIL" : (overlap && lifecycle ? "PASS" : "INCONCLUSIVE"), "PAUSE_HOLDING", index, id->device_id, why);
    }

    /* _CLEANUP: nothing while the case's own request may still run - its record-only session included, which then stays armed (record
     * only) until its driver-enforced expiry; the line is not PASS then (open_op below) */
    if (started && !done && irf != 0) {
        printf("    [EVIDENCE] PAUSE_HOLDING_CLEANUP: the held request has not returned: the record-only session 0x%016llX is left armed until its "
               "driver-enforced expiry (%u s)\n", irf, HOLDCTL_IRF_LIFETIME_S);
        irf_ok = TRUE;
    } else {
        irf_ok = holdctl_irf_clear(h, irf);
    }
    (void)owned_worker_wait(&trigger, 0);   /* an end since the waits above is collected */
    tdone = (const META_RESTART_JOB *)owned_worker_result(&trigger);
    if (tdone != NULL && !(tdone->opened && NT_SUCCESS(tdone->st))) {
        scheduled = FALSE;   /* refused or not sent: nothing was scheduled */
    }
    printf("    [EVIDENCE] IOCTL_FILTER_RESTART_ONE_INSTANCE: sent=%d returned=%d opened=%d ntstatus=0x%08lX (no evidence of a restart)\n", sent,
           tdone != NULL, tdone != NULL && tdone->opened, (unsigned long)(tdone != NULL ? tdone->st : (LONG)AVB_NTSTATUS_UNAVAILABLE));
    open_op = (started && !done) || (scheduled && (tdone == NULL || (lifecycle && stage != TAS_RESTART_COMPLETED)));
    if (started && !done) {
        printf("    [EVIDENCE] PAUSE_HOLDING_CLEANUP: the held request has not returned: no DISARM and no compensation; its handle and storage stay "
               "owned until the process ends\n");
    } else {
        std = holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);   /* the case's own arm; DISARM acts on an unused arm only */
        holdctl_print("DISARM of the case's own arm", std, info, &d);
        if (success && !scheduled) {
            if (!holdctl_step(id->net_luid, -HOLDCTL_PAUSE_STEP_NS, &comp)) {
                CloseHandle(h);
                if (!owned_worker_release(&trigger) && trigger.state == OWNED_WORKER_RUNNING) {
                    printf("    [EVIDENCE] the trigger's worker is left running: its handle and storage stay valid until the process ends\n");
                }
                verdict("CLEANUP_FAILED", "PAUSE_HOLDING_CLEANUP", index, id->device_id, "the compensation of the case's own PHC_OFFSET_ADJUST did not "
                        "complete: its step stays in the PHC");
                return;
            }
        } else if (success) {
            printf("    [EVIDENCE] PAUSE_HOLDING_CLEANUP: the own step of %+lld ns completed and a Restart of this case was scheduled: its bring-up "
                   "reseeds the PHC and its order against the held write is not observed, so the step is not compensated (the PHC is not "
                   "compared with before)\n", (long long)HOLDCTL_PAUSE_STEP_NS);
        }
    }
    if (open_op) {
        printf("    [EVIDENCE] PAUSE_HOLDING_CLEANUP: the held request or the trigger has not returned, or the Restart's end is not shown: an "
               "operation of this case may still act, reported below as still running\n");
    }
    if (!owned_worker_release(&trigger) && trigger.state == OWNED_WORKER_RUNNING) {
        printf("    [EVIDENCE] the trigger's worker is left running: its handle and storage stay valid until the process ends\n");
    }
    if (!irf_ok) {
        CloseHandle(h);
        verdict("CLEANUP_FAILED", "PAUSE_HOLDING_CLEANUP", index, id->device_id, "the case's record-only initialization session was not removed (see "
                "the evidence line): a fault value of this case may be left under the driver's Parameters key until its expiry");
        return;
    }
    c.ran = TRUE;
    c.disabled = TRUE;
    c.enabled = TRUE;
    c.h = h;   /* no NIC cycle in this case: the teardown cases' final verification on the case's own bound handle (closed there) */
    holdctl_teardown_final("PAUSE_HOLDING_CLEANUP", index, id, &c, open_op);
}

/* ---- CMP_UNHELD / CMP_HELD (#505 2026-12-03): the same PHC_OFFSET_ADJUST (HOLDCTL_CMP_OFFSET_NS, on its own bound handle) without and with a hold of
 * the case's own arm (400 ms). Each case proves its own starting state and verifies its own end; neither depends on the other or on an
 * earlier line. Anchors as the diagnosis: P0, 500 ms with no step, P1, the step, P2, 500 ms, P3, the compensation, P4, 500 ms, P5. Every
 * physical judgement uses the anchors' V2 samples and only when both are REGISTER_DERIVED (#505 r3); GET_CLOCK_CONFIG reports no source
 * and decides nothing here. Lines per case (prefix CMP_UNHELD or CMP_HELD):
 *   _START     control readable and neither ARMED nor HOLDING, the hardware PHC running at a measured rate (P0->P1). V2 not usable or the
 *              hardware PHC not running: one own bounded NIC cycle, then proven again; another time source: reported, no cycle; still not
 *              proven: every other line INCONCLUSIVE, no step sent
 *   _STATUS    the request's own result: STATUS_SUCCESS and status 0
 *   _CONTROL   unheld: the control unchanged by the request (state, holds, write marker); held: HOLDING of the own arm observed, then
 *              RELEASED with one more hold, source PHC_OFFSET_ADJUST, rc 0 and the markers in strict order
 *   _WORKER    held only: the request's end observed within its bound, its handle and storage released
 *   _EFFECT    physical: the interval of the PHC change P1->P2 less the change the pre-step rate predicts for that span. The requested
 *              offset outside it: FAIL; inside it, PASS only when the interval also excludes no change and its half-width is below the
 *              request (resolved), otherwise INCONCLUSIVE
 *   _RUNNING   physical: the rate interval P2->P3 against the rate interval P0->P1: disjoint FAIL, overlapping PASS
 *   _CLEANUP   own: an unconsumed own arm disarmed, the completed step compensated, the control neither ARMED nor HOLDING, the rate P4->P5
 *              as before, the net change P1->P4 (less the predicted change and the completed steps) an interval containing 0, and - from
 *              the case's own register snapshot taken before its step, TRGTTIML0/H0 written back as in CLEANUP once the request has
 *              returned - the snapshot registers unchanged (#505 r6, PR #546 review: a net-zero PHC alone is never a cleanup PASS)
 * No configured tolerance: every bound is a conservative interval from the measured QPC brackets (#505 r6, PR #546 review r4791256226). A V2
 * sample is one PHC value read at one instant inside its QPC bracket: the PHC value is exact, the instant is known only within the bracket.
 * So a span's wall time (QPC ns) lies in dWall -+ the two half-widths, the PHC rate against QPC in dPHC / (dWall -+ them), and a predicted PHC
 * change is that rate interval times the span's wall interval; QPC time never stands in for PHC time. A wall interval reaching 0 gives no
 * rate: not resolved, INCONCLUSIVE, never a verdict. The prediction assumes the pre-step rate across the step; _RUNNING checks the rate after
 * it. Status, markers, worker completion and the physical effect are judged apart; no line names a cause.
 * #505 r7 (Q 2026-12-04, investigation of the short steps): measurement samples M* on the case's own measurement handle - bound to the
 * same adapter, separate from the control handle and from the request's handle - M0 before the request; in the held case M1 and M2
 * during the hold, each counted as "during HOLDING" only when control QUERYs immediately before and after it show HOLDING of the same
 * (epoch, arm, hold begin marker), 150 ms apart (no dense loop); and a last sample right after the request returned. Each phase between
 * P1, the samples and P2 is printed as [DIAG] evidence: the PHC change less the pre-step rate's prediction, an interval, and whether it
 * contains the requested step and 0. Phases are resolved only as far as their intervals reach: external samples cannot show the driver's
 * internal read-to-write distance, and IOCTL return times are not used. No verdict changes.
 * #505 r8 (Q 2026-12-04, driver evidence): the Debug driver records each PHC_OFFSET_ADJUST that reaches its write decision - the read its
 * target was computed from (value, source, rc, QPC bracket), the target, the write call's bracket and, on the I226, each MMIO write of
 * the set sequence with its bracket - and QUERY version 2 reports it. The case reads it before and after its request (no read during the
 * hold) and prints the phases last sample -> R (that read), R -> W (the written target) and W -> first sample after the return. Those
 * brackets bound executed software accesses; they are not the device's latch or adoption instant. Evidence only, no verdict */
typedef struct {
    BOOL ok;                   /* both anchors have a usable V2 sample, in order */
    BOOL hw;                   /* ... and both are REGISTER_DERIVED: a hardware PHC span */
    const char *src_i, *src_j; /* the two samples' sources, printed with every judgement */
    double dwall, dphc, unc;   /* ns between the two V2 samples; unc: the two QPC bracket half-widths */
} HOLDCTL_SPAN;

/* The span between two V2 samples x and y (anchors, or the #505 r7 measurement samples) */
static void holdctl_span_reads(const HOLDCTL_DIAG *d, const HOLDCTL_HWREAD *x, const HOLDCTL_HWREAD *y, HOLDCTL_SPAN *s)
{
    double xm, ym;

    ZeroMemory(s, sizeof(*s));
    s->src_i = holdctl_src_name(x);
    s->src_j = holdctl_src_name(y);
    xm = (holdctl_diag_ns(d, x->q0) + holdctl_diag_ns(d, x->q1)) / 2.0;
    ym = (holdctl_diag_ns(d, y->q0) + holdctl_diag_ns(d, y->q1)) / 2.0;
    s->ok = x->ok && y->ok && ym > xm;
    s->hw = s->ok && holdctl_hw(x) && holdctl_hw(y);
    if (s->ok) {
        s->dwall = ym - xm;
        s->dphc = (double)(y->phc - x->phc);
        s->unc = (holdctl_diag_ns(d, x->q1) - holdctl_diag_ns(d, x->q0)) / 2.0 + (holdctl_diag_ns(d, y->q1) - holdctl_diag_ns(d, y->q0)) / 2.0;
    }
}

/* The span between the V2 samples of anchors i and j. Every CMP_* physical judgement uses these, never GET_CLOCK_CONFIG */
static void holdctl_span(const HOLDCTL_DIAG *d, int i, int j, HOLDCTL_SPAN *s)
{
    if (i >= d->n || j >= d->n) {
        ZeroMemory(s, sizeof(*s));
        s->src_i = "NOT TAKEN";
        s->src_j = "NOT TAKEN";
        return;
    }
    holdctl_span_reads(d, &d->a[i].hw, &d->a[j].hw, s);
}

/* #505 r6: a closed interval [lo, hi]; ok FALSE: not resolved (no bound) */
typedef struct {
    BOOL ok;
    double lo, hi;
} HOLDCTL_IV;

/* The span's wall time in QPC ns: dWall -+ the two bracket half-widths */
static HOLDCTL_IV holdctl_iv_wall(const HOLDCTL_SPAN *s)
{
    HOLDCTL_IV w;

    w.ok = s->hw;
    w.lo = s->dwall - s->unc;
    w.hi = s->dwall + s->unc;
    return w;
}

/* The hardware PHC rate across s in PHC ns per QPC ns: dPHC / (dWall -+ unc), conservative; not resolved when the wall interval reaches 0 */
static HOLDCTL_IV holdctl_iv_rate(const HOLDCTL_SPAN *s)
{
    HOLDCTL_IV r;
    double a, b;

    ZeroMemory(&r, sizeof(r));
    if (!s->hw || s->dwall - s->unc <= 0.0) {
        return r;
    }
    a = s->dphc / (s->dwall + s->unc);
    b = s->dphc / (s->dwall - s->unc);
    r.ok = TRUE;
    r.lo = a < b ? a : b;
    r.hi = a < b ? b : a;
    return r;
}

/* x times y: the smallest and the largest corner product */
static HOLDCTL_IV holdctl_iv_mul(HOLDCTL_IV x, HOLDCTL_IV y)
{
    HOLDCTL_IV r;
    double c[4];
    int i;

    c[0] = x.lo * y.lo;
    c[1] = x.lo * y.hi;
    c[2] = x.hi * y.lo;
    c[3] = x.hi * y.hi;
    r.ok = x.ok && y.ok;
    r.lo = c[0];
    r.hi = c[0];
    for (i = 1; i < 4; i++) {
        r.lo = c[i] < r.lo ? c[i] : r.lo;
        r.hi = c[i] > r.hi ? c[i] : r.hi;
    }
    return r;
}

/* The PHC change across s less the known steps less the change the rate predicts for s (rate times s's wall interval) */
static HOLDCTL_IV holdctl_iv_excess(const HOLDCTL_SPAN *s, HOLDCTL_IV rate, double steps_ns)
{
    HOLDCTL_IV pred = holdctl_iv_mul(rate, holdctl_iv_wall(s)), e;

    e.ok = pred.ok;
    e.lo = s->dphc - steps_ns - pred.hi;
    e.hi = s->dphc - steps_ns - pred.lo;
    return e;
}

/* #505 r13: the span between two V2 samples outside the drift diagnosis, on the QPC time base of holdctl_hw_wall_ns (bracket midpoints,
 * unc the two bracket half-widths), as holdctl_span_reads builds it for the anchors */
static void holdctl_span_hw(const HOLDCTL_HWREAD *x, const HOLDCTL_HWREAD *y, HOLDCTL_SPAN *s)
{
    double half = 0.0, wall = holdctl_hw_wall_ns(x, y, &half);

    ZeroMemory(s, sizeof(*s));
    s->src_i = holdctl_src_name(x);
    s->src_j = holdctl_src_name(y);
    s->ok = x->ok && y->ok && wall > 0.0;
    s->hw = s->ok && holdctl_hw(x) && holdctl_hw(y);
    if (s->ok) {
        s->dwall = wall;
        s->dphc = (double)(y->phc - x->phc);
        s->unc = half;
    }
}

/* #505 r13: the additional PHC deviation e (holdctl_iv_excess) against the tolerance, the whole interval decides: CONTINUOUS when it
 * lies strictly inside (-tol, tol) (the bound of tas_act_phc), DISCONTINUOUS when it lies wholly outside, otherwise not resolved
 * (UNMEASURED, never PASS) */
static TAS_ACT_PHC_FACT holdctl_phc_course(HOLDCTL_IV e, double tol_ns)
{
    if (!e.ok) {
        return TAS_ACT_PHC_UNMEASURED;
    }
    if (e.lo > -tol_ns && e.hi < tol_ns) {
        return TAS_ACT_PHC_CONTINUOUS;
    }
    return (e.hi <= -tol_ns || e.lo >= tol_ns) ? TAS_ACT_PHC_DISCONTINUOUS : TAS_ACT_PHC_UNMEASURED;
}

/* The rate interval across s against the one across base (P0->P1): 1 overlapping (consistent), 0 disjoint (a measured difference),
 * -1 not a hardware measurement or not resolved */
static int holdctl_rate_consistent(const HOLDCTL_SPAN *base, const HOLDCTL_SPAN *s, char *why, size_t bytes)
{
    HOLDCTL_IV r0, r;

    if (!base->hw || !s->hw) {
        sprintf_s(why, bytes, "no hardware PHC rate: V2 sources %s/%s before the step, %s/%s here", base->src_i, base->src_j, s->src_i, s->src_j);
        return -1;
    }
    r0 = holdctl_iv_rate(base);
    r = holdctl_iv_rate(s);
    if (!r0.ok || !r.ok) {
        sprintf_s(why, bytes, "rate not resolved: wall %.0f ns +-%.0f here, %.0f ns +-%.0f before the step (QPC brackets; an interval reaching 0 "
                  "gives no rate)", s->dwall, s->unc, base->dwall, base->unc);
        return -1;
    }
    sprintf_s(why, bytes, "rate [%.1f, %.1f] ppm over %.1f ms against [%.1f, %.1f] ppm before the step (PHC against QPC, dPHC / (dWall -+ the "
              "QPC brackets); V2, REGISTER_DERIVED)", (r.lo - 1.0) * 1e6, (r.hi - 1.0) * 1e6, s->dwall / 1e6, (r0.lo - 1.0) * 1e6,
              (r0.hi - 1.0) * 1e6);
    return r.hi < r0.lo || r0.hi < r.lo ? 0 : 1;
}

/* #505 r7: measurement samples of one CMP case (evidence only, see the block comment above) */
#define HOLDCTL_M_MAX    4
#define HOLDCTL_M_GAP_MS 150u   /* between the two during-hold samples; the case's hold is HOLDCTL_CMP_HOLD_MS */

typedef struct {
    HOLDCTL_HWREAD r;
    const char *label;
    BOOL during;   /* bracketed by HOLDING of the same (epoch, arm, hold begin) immediately before and after */
} HOLDCTL_MSAMPLE;

typedef struct {
    HANDLE h;                       /* the measurement handle: bound to the case's adapter, used for V2 only */
    HOLDCTL_MSAMPLE m[HOLDCTL_M_MAX];
    int n;
    unsigned v2_reads, queries;     /* the added work, printed */
    LONGLONG spent;                 /* QPC ticks inside the added reads and queries */
} HOLDCTL_MEAS;

static HOLDCTL_MSAMPLE *holdctl_m_take(HOLDCTL_MEAS *m, const HOLDCTL_DIAG *d, const char *label)
{
    HOLDCTL_MSAMPLE *x;

    if (m->n >= HOLDCTL_M_MAX) {
        return NULL;
    }
    x = &m->m[m->n++];
    ZeroMemory(x, sizeof(*x));
    x->label = label;
    x->r.src = AVB_PHC_SOURCE_UNKNOWN;
    if (m->h == INVALID_HANDLE_VALUE) {
        printf("        [DIAG] M%d '%s' not taken: no measurement handle\n", m->n - 1, label);
        return x;
    }
    holdctl_hwread(m->h, &x->r);
    m->v2_reads++;
    m->spent += x->r.q1 - x->r.q0;
    printf("        [DIAG] M%d '%s' V2 qpc=[%.0f,%.0f]ns st=0x%08lX info=%lu valid=%d source=%s rc=%d phc=%lld\n", m->n - 1, label,
           holdctl_diag_ns(d, x->r.q0), holdctl_diag_ns(d, x->r.q1), (unsigned long)x->r.st, (unsigned long)x->r.info, x->r.ok,
           holdctl_src_name(&x->r), x->r.rc, x->r.phc);
    return x;
}

/* One control QUERY on the control handle: HOLDING of the same (epoch, arm) and hold begin marker as ref */
static BOOL holdctl_m_holding(HANDLE hctl, HOLDCTL_MEAS *m, const AVB_DEBUG_PHC_HOLD_REQUEST *ref, const char *when)
{
    AVB_DEBUG_PHC_HOLD_REQUEST x;
    LARGE_INTEGER a, b;
    DWORD info = 0;
    LONG st;
    BOOL ok;

    ZeroMemory(&x, sizeof(x));
    QueryPerformanceCounter(&a);
    st = holdctl(hctl, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &x, &info);
    QueryPerformanceCounter(&b);
    m->queries++;
    m->spent += b.QuadPart - a.QuadPart;
    ok = st == 0 && info == sizeof(x) && x.state == AVB_DEBUG_PHC_HOLD_HOLDING && x.context_epoch == ref->context_epoch && x.arm_id == ref->arm_id &&
         x.hold_begin_seq == ref->hold_begin_seq;
    printf("        [DIAG] QUERY %s: 0x%08lX state %u (epoch, arm) (%llu, %llu) hold %llu..%llu: %s\n", when, (unsigned long)st, x.state, x.context_epoch,
           x.arm_id, x.hold_begin_seq, x.hold_end_seq, ok ? "HOLDING of the same own arm and hold" : "NOT the same HOLDING");
    return ok;
}

/* One phase between two V2 samples: the PHC change less the change the pre-step rate predicts (an interval), and whether it contains the
 * requested step and 0. Evidence only, never a verdict or a cause */
static void holdctl_m_phase(const HOLDCTL_DIAG *d, const char *name, const HOLDCTL_HWREAD *x, const HOLDCTL_HWREAD *y, HOLDCTL_IV r01,
                            const char *kind)
{
    HOLDCTL_SPAN sp;
    HOLDCTL_IV e;
    double off = (double)HOLDCTL_CMP_OFFSET_NS;

    holdctl_span_reads(d, x, y, &sp);
    if (!sp.hw || !r01.ok) {
        printf("        [DIAG] phase %s: no hardware measurement (V2 %s/%s, in order %d, pre-step rate %s)\n", name, sp.src_i, sp.src_j, sp.ok,
               r01.ok ? "resolved" : "NOT resolved");
        return;
    }
    e = holdctl_iv_excess(&sp, r01, 0.0);
    printf("        [DIAG] phase %s: PHC change less the pre-step rate's prediction [%.0f, %.0f] ns over dWall %.3f ms +-%.0f ns (%s); "
           "contains the requested %+lld ns: %s; contains 0: %s\n", name, e.lo, e.hi, sp.dwall / 1e6, sp.unc, kind, (long long)HOLDCTL_CMP_OFFSET_NS,
           off >= e.lo && off <= e.hi ? "yes" : "no", e.lo <= 0.0 && e.hi >= 0.0 ? "yes" : "no");
}

/* #505 r8: one QUERY in version 2 on the control handle: the version-1 record, then the context's last PHC_OFFSET_ADJUST record */
static LONG holdctl_opq(HANDLE h, AVB_DEBUG_PHC_HOLD_REQUEST_V2 *x, DWORD *info)
{
    ZeroMemory(x, sizeof(*x));
    x->hold.version = AVB_DEBUG_PHC_HOLD_VERSION_2;
    x->hold.action = AVB_DEBUG_PHC_HOLD_QUERY;
    *info = 0;
    return avb_ioctl_ntstatus(h, IOCTL_AVB_DEBUG_PHC_RESEED_HOLD, x, sizeof(*x), x, sizeof(*x), info);
}

static const char *holdctl_op_src_name(avb_u32 s)
{
    switch (s) {
    case AVB_DEBUG_PHC_OP_SRC_DEVICE:      return "DEVICE (get_systime, SYSTIM register reads)";
    case AVB_DEBUG_PHC_OP_SRC_PLATFORM:    return "PLATFORM (read_timestamp fallback)";
    case AVB_DEBUG_PHC_OP_SRC_SYSTEM_TIME: return "SYSTEM_TIME (KeQuerySystemTime fallback, not the PHC)";
    case AVB_DEBUG_PHC_OP_SRC_READ_TS:     return "READ_TS (AvbReadTimestamp after intel_gettime failed)";
    default:                               return "NONE";
    }
}

/* #505 r8: the driver's record of the case's own request (Debug driver, QUERY version 2), set against the measurement samples. R is the
 * PHC value the driver computed its target from, at an instant inside its read bracket; W is the written target, placed inside the QPC
 * window of the device's MMIO writes (the whole write call when no MMIO write was recorded). Those brackets bound when the driver executed
 * its read and issued its writes, not when the device latched a value or adopted the written time. Evidence only: no verdict, no cause */
static void holdctl_op_report(const char *p, const HOLDCTL_DIAG *d, LONG st, DWORD info, const AVB_DEBUG_PHC_HOLD_REQUEST_V2 *x, avb_u64 seq_before,
                              avb_u64 own_arm, BOOL held, const HOLDCTL_HWREAD *before, const char *before_name, const HOLDCTL_HWREAD *after,
                              const char *after_name, HOLDCTL_IV r01)
{
    const AVB_DEBUG_PHC_OP_RECORD *o = &x->op;
    HOLDCTL_HWREAD rd, wr;
    avb_u32 i, n;
    BOOL ours, usable;
    char name[200];

    if (st != 0 || info != sizeof(*x)) {
        printf("    [DIAG] %s driver record: QUERY version 2 0x%08lX information %lu (required %u): not read\n", p, (unsigned long)st,
               (unsigned long)info, (unsigned)sizeof(*x));
        return;
    }
    n = o->mmio_count < AVB_DEBUG_PHC_OP_MAX_MMIO ? o->mmio_count : AVB_DEBUG_PHC_OP_MAX_MMIO;
    printf("    [EVIDENCE] %s driver record: marker %llu (before the request %llu) arm %llu offset %+lld flags 0x%X; read source %s rc %d value %llu "
           "qpc=[%.0f,%.0f]ns; target %llu (target - read %+lld ns); write call qpc=[%.0f,%.0f]ns rc %d; %u MMIO writes; QPC frequency %lld "
           "(test %lld)\n", p, o->op_seq, seq_before, o->arm_id, (long long)o->offset_ns, o->flags, holdctl_op_src_name(o->read_source), o->read_rc,
           o->read_value, holdctl_diag_ns(d, o->read_qpc_before), holdctl_diag_ns(d, o->read_qpc_after), o->target,
           (long long)(o->target - o->read_value), holdctl_diag_ns(d, o->write_qpc_before), holdctl_diag_ns(d, o->write_qpc_after), o->write_rc,
           o->mmio_count, (long long)o->qpc_frequency, (long long)d->freq);
    for (i = 0; i < n; i++) {
        printf("        [EVIDENCE] MMIO write %u: offset 0x%05X value 0x%08X rc %d qpc=[%.0f,%.0f]ns\n", i, o->mmio[i].offset, o->mmio[i].value,
               o->mmio[i].rc, holdctl_diag_ns(d, o->mmio[i].qpc_before), holdctl_diag_ns(d, o->mmio[i].qpc_after));
    }
    /* #505 r10: a held request re-reads 1..AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS times within AVB_DEBUG_PHC_REREAD_WINDOW_US before its write,
     * or refuses (STALE_REFUSED, no write); an unheld one takes no re-read */
    printf("        [EVIDENCE] %s re-reads %u (held: 1..%u, window %u us), stale refused %s\n", p, o->read_attempts,
           (unsigned)AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS, (unsigned)AVB_DEBUG_PHC_REREAD_WINDOW_US,
           (o->flags & AVB_DEBUG_PHC_OP_STALE_REFUSED) != 0 ? "YES (no write)" : "no");
    ours = o->op_seq > seq_before && o->arm_id == own_arm && o->offset_ns == HOLDCTL_CMP_OFFSET_NS && (o->flags & AVB_DEBUG_PHC_OP_WROTE) != 0 &&
           ((o->flags & AVB_DEBUG_PHC_OP_REREAD) != 0) == (held != FALSE) &&
           (held ? (o->read_attempts >= 1u && o->read_attempts <= AVB_DEBUG_PHC_REREAD_MAX_ATTEMPTS) : o->read_attempts == 0u);
    printf("        [DIAG] the record is this request's: %s (new marker, arm %llu required %llu, offset, write made, %s)\n", ours ? "yes" : "NO",
           o->arm_id, own_arm, held ? "target from the re-read after the hold, attempts in range" : "no re-read");
    usable = ours && o->read_rc == 0 && o->read_source == AVB_DEBUG_PHC_OP_SRC_DEVICE && o->write_rc == 0 && o->qpc_frequency == d->freq;
    if (!usable) {
        printf("        [DIAG] no comparison with the samples (required: this request's record, a DEVICE read with rc 0, write rc 0, the same QPC "
               "frequency)\n");
        return;
    }
    ZeroMemory(&rd, sizeof(rd));
    rd.ok = TRUE;
    rd.src = AVB_PHC_SOURCE_REGISTER_DERIVED;   /* for the span arithmetic: a DEVICE read is the same get_systime as a V2 sample */
    rd.phc = (long long)o->read_value;
    rd.q0 = o->read_qpc_before;
    rd.q1 = o->read_qpc_after;
    wr = rd;
    wr.phc = (long long)o->target;
    wr.q0 = n > 0 ? o->mmio[0].qpc_before : o->write_qpc_before;
    wr.q1 = n > 0 ? o->mmio[n - 1].qpc_after : o->write_qpc_after;
    printf("        [DIAG] read to write: from the read bracket to the %s: [%.1f, %.1f] us (QPC; executed software accesses, not the device's "
           "adoption)\n", n > 0 ? "MMIO write window" : "write call", (holdctl_diag_ns(d, wr.q0) - holdctl_diag_ns(d, rd.q1)) / 1e3,
           (holdctl_diag_ns(d, wr.q1) - holdctl_diag_ns(d, rd.q0)) / 1e3);
    sprintf_s(name, sizeof(name), "%s -> R (the driver's read the target was computed from)", before_name);
    holdctl_m_phase(d, name, before, &rd, r01, "V2 and the driver's DEVICE read");
    holdctl_m_phase(d, "R -> W (the written target against that read)", &rd, &wr, r01, "the driver's read and target");
    sprintf_s(name, sizeof(name), "W -> %s (the PHC after the writes, from the written target)", after_name);
    holdctl_m_phase(d, name, &wr, after, r01, "the written target and V2");
}

/* _START: QUERY, then P0, 500 ms with no step, P1. *active: an arm the case did not acquire is active (left alone, no recovery).
 * *recover: a recovery NIC cycle may establish the state (V2 not readable, or a hardware PHC that does not run); a time source other
 * than REGISTER_DERIVED is reported, never "recovered" by a NIC cycle */
static BOOL holdctl_cmp_prove(HANDLE h, const AVB_ADAPTER_IDENTITY_REQUEST *id, HOLDCTL_DIAG *d, AVB_DEBUG_PHC_HOLD_REQUEST *q, BOOL *active,
                              BOOL *recover, char *why, size_t bytes)
{
    HOLDCTL_SPAN s;
    DWORD info = 0;
    LONG st = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, q, &info);

    *recover = FALSE;
    holdctl_print("QUERY for the starting state", st, info, q);
    ZeroMemory(d, sizeof(*d));
    holdctl_diag_anchor(d, h, id, "P0 start");
    Sleep(HOLDCTL_CMP_FREE_MS);
    holdctl_diag_anchor(d, h, id, "P1 before the step");
    holdctl_span(d, 0, 1, &s);
    *active = st == 0 && info == sizeof(*q) && holdctl_active(q);
    if (st != 0 || info != sizeof(*q)) {
        sprintf_s(why, bytes, "the control state is not readable (QUERY 0x%08lX, %lu bytes)", (unsigned long)st, (unsigned long)info);
        return FALSE;
    }
    if (*active) {
        sprintf_s(why, bytes, "an arm this case did not acquire is active ((epoch, arm) (%llu, %llu) state %u): it is left alone", q->context_epoch,
                  q->arm_id, q->state);
        return FALSE;
    }
    if (!s.ok) {
        sprintf_s(why, bytes, "the V2 samples P0/P1 are not usable (%s/%s)", s.src_i, s.src_j);
        *recover = TRUE;
        return FALSE;
    }
    if (!s.hw) {
        sprintf_s(why, bytes, "the time source is not the hardware PHC (V2 %s/%s): its physical state is not observable here", s.src_i, s.src_j);
        return FALSE;
    }
    if (s.dphc <= 0.5 * s.dwall) {
        sprintf_s(why, bytes, "the hardware PHC is not running: %.0f ns in %.0f ns wall time (P0->P1, V2 REGISTER_DERIVED)", s.dphc, s.dwall);
        *recover = TRUE;
        return FALSE;
    }
    {
        HOLDCTL_IV r = holdctl_iv_rate(&s);
        sprintf_s(why, bytes, "control (epoch, arm) (%llu, %llu) state %u holds %u; hardware PHC running, rate [%.1f, %.1f] ppm over %.1f ms +-%.0f ns "
                  "(P0->P1 against QPC, V2 REGISTER_DERIVED)", q->context_epoch, q->arm_id, q->state, q->holds_completed, (r.lo - 1.0) * 1e6,
                  (r.hi - 1.0) * 1e6, s.dwall / 1e6, s.unc);
    }
    return TRUE;
}

/* Returns TRUE when the case leaves its held request running (its worker owns its handle and storage until the process ends) */
static BOOL holdctl_compare(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, BOOL held)
{
    const char *p = held ? "CMP_HELD" : "CMP_UNHELD";
    char l_start[40], l_status[40], l_control[40], l_worker[40], l_effect[40], l_running[40], l_cleanup[40];
    AVB_DEBUG_PHC_HOLD_REQUEST q, a, r, after, fin, dq;
    HOLDCTL_DIAG d;
    HOLDCTL_CYCLE c;
    HOLDCTL_SPAN s01, s12, s23, s14, s45;
    HOLDCTL_IV r01;              /* the hardware PHC rate P0->P1 (V2) against QPC, conservative */
    HOLDCTL_STATE creg, cpost;   /* #505 r6: the case's own register baseline before its step, and the state at its cleanup */
    unsigned compared = 0, not_applicable = 0, unmeasured_regs = 0;
    int differing = -1;
    HOLDCTL_MEAS m;                                                         /* #505 r7: measurement samples */
    HOLDCTL_MSAMPLE *m0 = NULL, *m1 = NULL, *m2 = NULL, *mlast = NULL;
    AVB_DEBUG_PHC_HOLD_REQUEST_V2 opq;                                      /* #505 r8: the driver's record of the request */
    LONG stop = (LONG)AVB_NTSTATUS_UNAVAILABLE, stop0;
    DWORD opinfo = 0, opinfo0 = 0;
    avb_u64 op_seq_before = 0;
    BOOL op_read = FALSE;
    HOLDCTL_PHC_JOB start, job, comp;
    OWNED_WORKER w;
    DEVINST inst = 0;
    HANDLE h;
    LONG st = (LONG)AVB_NTSTATUS_UNAVAILABLE, sta = (LONG)AVB_NTSTATUS_UNAVAILABLE, stafter = (LONG)AVB_NTSTATUS_UNAVAILABLE, stf;
    DWORD info = 0, t0;
    BOOL proven, active = FALSE, recover = FALSE, recovered = FALSE, armed_own = FALSE, sent = FALSE, done = FALSE, seen = FALSE, own = FALSE, released = FALSE;
    BOOL completed, comp_ok = TRUE, failed, unmeasured;
    int rc;
    char why[1600], start_why[400], part[400];

    sprintf_s(l_start, sizeof(l_start), "%s_START", p);
    sprintf_s(l_status, sizeof(l_status), "%s_STATUS", p);
    sprintf_s(l_control, sizeof(l_control), "%s_CONTROL", p);
    sprintf_s(l_worker, sizeof(l_worker), "%s_WORKER", p);
    sprintf_s(l_effect, sizeof(l_effect), "%s_EFFECT", p);
    sprintf_s(l_running, sizeof(l_running), "%s_RUNNING", p);
    sprintf_s(l_cleanup, sizeof(l_cleanup), "%s_CLEANUP", p);
    printf("\n  --- %s: PHC_OFFSET_ADJUST %+lld ns %s ---\n", p, (long long)HOLDCTL_CMP_OFFSET_NS, held ? "held by the case's own arm (400 ms)" : "without a hold");
    ZeroMemory(&c, sizeof(c));
    c.h = INVALID_HANDLE_VALUE;
    ZeroMemory(&w, sizeof(w));
    ZeroMemory(&job, sizeof(job));
    ZeroMemory(&a, sizeof(a));
    ZeroMemory(&r, sizeof(r));
    ZeroMemory(&after, sizeof(after));

    h = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    if (h == INVALID_HANDLE_VALUE) {
        const char *const all[] = { l_start, l_status, l_control, l_effect, l_running, l_cleanup, l_worker };   /* _WORKER last: held only */
        holdctl_lines(all, held ? 7u : 6u, "BLOCKED", index, id, "no handle could be bound to this adapter (OPEN_ADAPTER_BY_LUID): nothing sent");
        return FALSE;
    }
    proven = holdctl_cmp_prove(h, id, &d, &q, &active, &recover, start_why, sizeof(start_why));
    if (!proven && recover) {
        printf("    [EVIDENCE] %s: starting state not proven (%s): one own bounded NIC cycle, then proven again\n", p, start_why);
        CloseHandle(h);   /* an open bound handle must not hold the adapter context across the detach */
        h = INVALID_HANDLE_VALUE;
        if (find_devinst(id->net_luid, &inst)) {
            holdctl_cycle(inst, id, &c);
            recovered = TRUE;
            h = c.h;
            c.h = INVALID_HANDLE_VALUE;
        }
        if (h != INVALID_HANDLE_VALUE) {
            proven = holdctl_cmp_prove(h, id, &d, &q, &active, &recover, start_why, sizeof(start_why));
        } else {
            sprintf_s(start_why, sizeof(start_why), "the recovery NIC cycle %s (disable %d, enable %d): no bound handle", recovered ? "did not return the adapter" :
                      "could not be requested (no device node)", c.disabled, c.enabled);
        }
    }
    if (!proven) {
        const char *const rest[] = { l_status, l_control, l_effect, l_running, l_worker };   /* _WORKER last: the held case only */
        sprintf_s(why, sizeof(why), "%s%s", recovered ? "after the case's own recovery NIC cycle: " : "", start_why);
        verdict("INCONCLUSIVE", l_start, index, id->device_id, why);
        holdctl_lines(rest, held ? 5u : 4u, "INCONCLUSIVE", index, id, "no proven starting state (see _START): the step was not sent (never PASS)");
        if (recovered && h == INVALID_HANDLE_VALUE) {
            verdict("CLEANUP_FAILED", l_cleanup, index, id->device_id, "the case's recovery NIC cycle did not complete or the adapter did not return; a "
                    "timed-out disable may still be pending in Windows. Operator: NIC cycle of this adapter");
        } else {
            verdict("INCONCLUSIVE", l_cleanup, index, id->device_id, "no step was sent: nothing of this case to restore (never PASS)");
        }
        if (h != INVALID_HANDLE_VALUE) {
            CloseHandle(h);
        }
        return FALSE;
    }
    sprintf_s(why, sizeof(why), "%s%s", recovered ? "after the case's own recovery NIC cycle: " : "", start_why);
    verdict("PASS", l_start, index, id->device_id, why);
    holdctl_capture(h, &creg, FALSE);   /* #505 r6: the case's own register baseline, before its step */
    printf("    [EVIDENCE] %s: own register baseline before the step: snapshot %s\n", p, creg.snap_ok ? "read" : "NOT read");
    ZeroMemory(&m, sizeof(m));
    m.h = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);   /* #505 r7: its own handle, bound to this adapter, V2 only */
    printf("    [EVIDENCE] %s: measurement handle %s (bound to luid 0x%016llX; separate from the control handle and the request's handle)\n", p,
           m.h != INVALID_HANDLE_VALUE ? "opened" : "NOT opened", id->net_luid);
    /* #505 r8: the record's marker before the request, so the record read after it can be attributed to this request */
    stop0 = holdctl_opq(h, &opq, &opinfo0);
    op_seq_before = stop0 == 0 && opinfo0 == sizeof(opq) ? opq.op.op_seq : 0;
    printf("    [DIAG] %s driver record before the request: QUERY version 2 0x%08lX information %lu, marker %llu\n", p, (unsigned long)stop0,
           (unsigned long)opinfo0, op_seq_before);

    /* The step: the same request, unheld on its own handle, or held by the case's own arm through a worker on its own handle */
    ZeroMemory(&start, sizeof(start));
    start.luid = id->net_luid;
    start.offset_ns = HOLDCTL_CMP_OFFSET_NS;
    if (!held) {
        sent = TRUE;
        ZeroMemory(&job, sizeof(job));
        job.luid = id->net_luid;
        job.offset_ns = HOLDCTL_CMP_OFFSET_NS;
        m0 = holdctl_m_take(&m, &d, "M0 before the request");
        (void)holdctl_phc_worker(&job);   /* as holdctl_step, with the sample right after the return and the line printed after it */
        mlast = holdctl_m_take(&m, &d, "M1 right after the request returned");
        printf("    [EVIDENCE] PHC_OFFSET_ADJUST %+lld ns: opened=%d ntstatus=0x%08lX status=0x%X %lu ms\n", (long long)HOLDCTL_CMP_OFFSET_NS, job.opened,
               (unsigned long)job.st, job.status, (unsigned long)job.ms);
        done = TRUE;
        stop = holdctl_opq(h, &opq, &opinfo);   /* #505 r8: printed with the phases */
        op_read = TRUE;
        stafter = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &after, &info);
        holdctl_print("QUERY after the unheld request", stafter, info, &after);
    } else {
        sta = holdctl(h, AVB_DEBUG_PHC_HOLD_ARM, HOLDCTL_CMP_HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &a, &info);
        holdctl_print("the case's own ARM", sta, info, &a);
        armed_own = sta == 0 && info == sizeof(a) && a.state == AVB_DEBUG_PHC_HOLD_ARMED && a.arm_id != 0 && a.arm_id != q.arm_id &&
                    a.context_epoch == q.context_epoch && a.net_luid == id->net_luid;
        if (armed_own) {
            m0 = holdctl_m_take(&m, &d, "M0 before the request");
            sent = owned_worker_start(&w, holdctl_phc_worker, &start, sizeof(start));
            t0 = GetTickCount();
            while (sent && GetTickCount() - t0 < HOLDCTL_HOLDING_MS) {
                st = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
                if (st == 0 && r.state == AVB_DEBUG_PHC_HOLD_HOLDING) {
                    seen = TRUE;
                    own = r.arm_id == a.arm_id && r.context_epoch == a.context_epoch;
                    holdctl_print("QUERY while the request is held", st, info, &r);
                    break;
                }
                Sleep(2);
            }
            if (seen && own) {   /* #505 r7: two samples during the hold, each bracketed by HOLDING of the same own arm and hold */
                m1 = holdctl_m_take(&m, &d, "M1 during the hold");   /* before: the HOLDING QUERY just printed */
                if (m1 != NULL) {
                    m1->during = holdctl_m_holding(h, &m, &r, "after M1");
                }
                Sleep(HOLDCTL_M_GAP_MS);
                {
                    BOOL before = holdctl_m_holding(h, &m, &r, "before M2");
                    m2 = holdctl_m_take(&m, &d, "M2 during the hold");
                    if (m2 != NULL) {
                        m2->during = before && holdctl_m_holding(h, &m, &r, "after M2");
                    }
                }
            }
            if (sent && owned_worker_wait(&w, HOLDCTL_WORKER_MS) == OWNED_WORKER_RUNNING) {
                printf("    [EVIDENCE] the held request did not return within %u ms; waiting up to %u ms more\n", HOLDCTL_WORKER_MS, HOLDCTL_SETTLE_MS);
                (void)owned_worker_wait(&w, HOLDCTL_SETTLE_MS);
            }
            if (sent) {
                mlast = holdctl_m_take(&m, &d, owned_worker_result(&w) != NULL ? "M3 right after the request returned" :
                                       "M3 after the bounded wait, the request NOT returned");
            }
            if (sent && owned_worker_result(&w) != NULL) {
                job = *(const HOLDCTL_PHC_JOB *)owned_worker_result(&w);
                done = TRUE;
                released = job.closed && owned_worker_release(&w);
                printf("    [EVIDENCE] held PHC_OFFSET_ADJUST %+lld ns: opened=%d ntstatus=0x%08lX status=0x%X %lu ms, own handle closed=%d\n",
                       (long long)HOLDCTL_CMP_OFFSET_NS, job.opened, (unsigned long)job.st, job.status, (unsigned long)job.ms, job.closed);
                stop = holdctl_opq(h, &opq, &opinfo);   /* #505 r8: only once the request returned; printed with the phases */
                op_read = TRUE;
            }
            stafter = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &after, &info);
            holdctl_print("QUERY after the held request", stafter, info, &after);
        } else if (sta == 0) {
            LONG std = holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &dq, &info);   /* accepted: the case's own arm */
            holdctl_print("DISARM of the case's own arm", std, info, &dq);
        }
    }
    completed = done && job.opened && job.st == 0;
    holdctl_diag_step(&d, HOLDCTL_CMP_OFFSET_NS, completed);
    holdctl_diag_anchor(&d, h, id, "P2 after the step");
    Sleep(HOLDCTL_CMP_FREE_MS);
    holdctl_diag_anchor(&d, h, id, "P3 after 500 ms with no step");

    /* _STATUS */
    if (!sent) {
        verdict("INCONCLUSIVE", l_status, index, id->device_id, held ? "the case's own arm is not established (see _CONTROL): the request was not sent" :
                "the request was not sent");
    } else if (!done) {
        verdict("INCONCLUSIVE", l_status, index, id->device_id, "the request has not returned: its result is not known");
    } else {
        sprintf_s(why, sizeof(why), "opened=%d ntstatus=0x%08lX status=0x%X after %lu ms: required STATUS_SUCCESS and status 0", job.opened,
                  (unsigned long)job.st, job.status, (unsigned long)job.ms);
        verdict(job.opened && job.st == 0 && job.status == 0 ? "PASS" : "FAIL", l_status, index, id->device_id, why);
    }
    /* _CONTROL */
    if (!held) {
        sprintf_s(why, sizeof(why), "before (epoch, arm) (%llu, %llu) state %u holds %u write marker %llu; after (QUERY 0x%08lX) (%llu, %llu) state %u holds %u "
                  "write marker %llu: required unchanged", q.context_epoch, q.arm_id, q.state, q.holds_completed, q.phc_write_done_seq,
                  (unsigned long)stafter, after.context_epoch, after.arm_id, after.state, after.holds_completed, after.phc_write_done_seq);
        verdict(stafter != 0 ? "INCONCLUSIVE" : (after.context_epoch == q.context_epoch && after.arm_id == q.arm_id && after.state == q.state &&
                after.holds_completed == q.holds_completed && after.phc_write_done_seq == q.phc_write_done_seq ? "PASS" : "FAIL"), l_control, index,
                id->device_id, why);
    } else if (!armed_own) {
        sprintf_s(why, sizeof(why), "the case's own ARM is not established: 0x%08lX state %u (epoch, arm) (%llu, %llu)", (unsigned long)sta, a.state,
                  a.context_epoch, a.arm_id);
        verdict("INCONCLUSIVE", l_control, index, id->device_id, why);
    } else if (!done) {
        verdict("INCONCLUSIVE", l_control, index, id->device_id, "the held request has not returned: the end of its hold is not recorded");
    } else {
        sprintf_s(why, sizeof(why), "HOLDING of the own (epoch, arm) observed %d; after (QUERY 0x%08lX) (%llu, %llu) state %u holds %u -> %u src %u rc %d "
                  "markers %llu<%llu<%llu<%llu<%llu elapsed %u us (recorded, not judged)", seen && own, (unsigned long)stafter, after.context_epoch,
                  after.arm_id, after.state, a.holds_completed, after.holds_completed, after.phc_source, after.phc_rc, after.armed_seq,
                  after.hold_begin_seq, after.hold_end_seq, after.phc_write_enter_seq, after.phc_write_done_seq, after.hold_elapsed_us);
        verdict(seen && own && stafter == 0 && after.arm_id == a.arm_id && after.context_epoch == a.context_epoch &&
                after.state == AVB_DEBUG_PHC_HOLD_RELEASED && after.holds_completed == a.holds_completed + 1 &&
                after.phc_source == AVB_DEBUG_PHC_HOLD_SRC_PHC_OFFSET_ADJUST && after.phc_rc == 0 && after.armed_seq < after.hold_begin_seq &&
                after.hold_begin_seq < after.hold_end_seq && after.hold_end_seq < after.phc_write_enter_seq &&
                after.phc_write_enter_seq < after.phc_write_done_seq ? "PASS" : "FAIL", l_control, index, id->device_id, why);
    }
    /* _WORKER (held) */
    if (held) {
        if (!sent) {
            verdict("INCONCLUSIVE", l_worker, index, id->device_id, "the request was not sent");
        } else if (!done) {
            sprintf_s(why, sizeof(why), "the held request did not return within %u ms: a waiter is left; its handle and storage stay owned until the "
                      "process ends", HOLDCTL_WORKER_MS + HOLDCTL_SETTLE_MS);
            verdict("FAIL", l_worker, index, id->device_id, why);
        } else {
            sprintf_s(why, sizeof(why), "end observed after %lu ms; own handle closed=%d, thread handle and storage freed=%d", (unsigned long)job.ms, job.closed,
                      released);
            verdict(released ? "PASS" : "FAIL", l_worker, index, id->device_id, why);
        }
    }
    /* _EFFECT: physical, apart from status, markers and completion; only from REGISTER_DERIVED V2 samples */
    holdctl_span(&d, 0, 1, &s01);
    r01 = holdctl_iv_rate(&s01);
    holdctl_span(&d, 1, 2, &s12);
    if (!sent) {
        verdict("INCONCLUSIVE", l_effect, index, id->device_id, "the request was not sent");
    } else if (!done) {
        verdict("INCONCLUSIVE", l_effect, index, id->device_id, "the request has not returned: it may still change the PHC");
    } else if (!s12.hw || !s01.hw) {
        sprintf_s(why, sizeof(why), "no hardware PHC measurement across the step: V2 sources P0/P1 %s/%s, P1/P2 %s/%s", s01.src_i, s01.src_j, s12.src_i,
                  s12.src_j);
        verdict("INCONCLUSIVE", l_effect, index, id->device_id, why);
    } else if (!r01.ok) {
        sprintf_s(why, sizeof(why), "the pre-step rate is not resolved: P0->P1 wall %.0f ns +-%.0f (QPC brackets), so no PHC change can be predicted",
                  s01.dwall, s01.unc);
        verdict("INCONCLUSIVE", l_effect, index, id->device_id, why);
    } else {
        HOLDCTL_IV e = holdctl_iv_excess(&s12, r01, 0.0);
        double off = (double)HOLDCTL_CMP_OFFSET_NS;
        BOOL hit = off >= e.lo && off <= e.hi, none = e.lo <= 0.0 && e.hi >= 0.0, wide = (e.hi - e.lo) / 2.0 >= fabs(off);
        sprintf_s(why, sizeof(why), "hardware PHC change across the step less the change the pre-step rate predicts: [%.0f, %.0f] ns (V2 REGISTER_DERIVED; "
                  "dWall %.1f ms +-%.0f ns, dPHC %.0f ns, pre-step rate [%.1f, %.1f] ppm) against the requested %+lld ns: %s", e.lo, e.hi,
                  s12.dwall / 1e6, s12.unc, s12.dphc, (r01.lo - 1.0) * 1e6, (r01.hi - 1.0) * 1e6, (long long)HOLDCTL_CMP_OFFSET_NS,
                  !hit ? "outside the interval" : (none ? "inside, but so is no change: not resolved" :
                  (wide ? "inside, but the half-width does not resolve the request" : "inside, no change excluded, resolved")));
        verdict(!hit ? "FAIL" : (none || wide ? "INCONCLUSIVE" : "PASS"), l_effect, index, id->device_id, why);
    }
    /* #505 r7: the phases between P1, the measurement samples and P2 (evidence only, no verdict, no cause) */
    if (m0 != NULL && d.n > 2) {
        const HOLDCTL_HWREAD *p1 = &d.a[1].hw, *p2 = &d.a[2].hw;
        printf("    [DIAG] %s phases (measurement handle; %u V2 reads and %u control QUERYs added, %.3f ms inside them, %u ms sleep between the "
               "during-hold samples):\n", p, m.v2_reads, m.queries, (double)m.spent * 1e3 / (double)d.freq, (m1 != NULL && m2 != NULL) ? HOLDCTL_M_GAP_MS : 0u);
        holdctl_m_phase(&d, "P1 -> M0 (before the request)", p1, &m0->r, r01, "V2 REGISTER_DERIVED");
        if (!held) {
            if (mlast != NULL) {
                holdctl_m_phase(&d, "M0 -> M1 (the request issued and returned)", &m0->r, &mlast->r, r01, "V2 REGISTER_DERIVED");
                holdctl_m_phase(&d, "M1 -> P2 (after the request)", &mlast->r, p2, r01, "V2 REGISTER_DERIVED");
            }
        } else if (m1 != NULL && m2 != NULL && m1->during && m2->during && mlast != NULL) {
            holdctl_m_phase(&d, "M0 -> M1 (the request issued; its hold observed before and after M1)", &m0->r, &m1->r, r01, "V2 REGISTER_DERIVED");
            holdctl_m_phase(&d, "M1 -> M2 (both during the same HOLDING)", &m1->r, &m2->r, r01, "V2 REGISTER_DERIVED");
            holdctl_m_phase(&d, "M2 -> M3 (the hold ended and the request returned)", &m2->r, &mlast->r, r01, "V2 REGISTER_DERIVED");
            holdctl_m_phase(&d, "M3 -> P2 (after the request)", &mlast->r, p2, r01, "V2 REGISTER_DERIVED");
        } else if (mlast != NULL) {
            printf("        [DIAG] no sample pair established during HOLDING (M1 %s, M2 %s): only the whole request is resolved\n",
                   m1 == NULL ? "not taken" : (m1->during ? "during" : "NOT during"), m2 == NULL ? "not taken" : (m2->during ? "during" : "NOT during"));
            holdctl_m_phase(&d, "M0 -> M3 (the request issued and returned)", &m0->r, &mlast->r, r01, "V2 REGISTER_DERIVED");
            holdctl_m_phase(&d, "M3 -> P2 (after the request)", &mlast->r, p2, r01, "V2 REGISTER_DERIVED");
        }
        /* #505 r8: the driver's read and written target between the last sample before them and the first after the return (2 more
         * QUERYs on the control handle, none during the hold) */
        if (op_read && mlast != NULL) {
            BOOL hold_pair = held && m1 != NULL && m2 != NULL && m1->during && m2->during;
            holdctl_op_report(p, &d, stop, opinfo, &opq, op_seq_before, held ? a.arm_id : 0u, held, hold_pair ? &m2->r : &m0->r, hold_pair ? "M2" : "M0",
                              &mlast->r, held ? "M3" : "M1", r01);
        }
    }
    /* _RUNNING: physical */
    holdctl_span(&d, 2, 3, &s23);
    rc = holdctl_rate_consistent(&s01, &s23, part, sizeof(part));
    if (!sent) {
        verdict("INCONCLUSIVE", l_running, index, id->device_id, "the request was not sent");
    } else {
        sprintf_s(why, sizeof(why), "after the step (P2->P3): %s; %s", part, rc == 1 ? "consistent" : (rc == 0 ? "a measured difference" : "not measured"));
        verdict(rc == 1 ? "PASS" : (rc == 0 ? "FAIL" : "INCONCLUSIVE"), l_running, index, id->device_id, why);
    }

    /* _CLEANUP: the case's own restoration and its own verification */
    if (held && armed_own) {
        LONG stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &dq, &info);
        if (stq == 0 && dq.state == AVB_DEBUG_PHC_HOLD_ARMED && dq.arm_id == a.arm_id && dq.context_epoch == a.context_epoch) {
            LONG std = holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &dq, &info);   /* unconsumed: it would hold the compensation */
            holdctl_print("DISARM of the case's unconsumed arm", std, info, &dq);
        }
    }
    if (held && sent && !done) {
        verdict("INCONCLUSIVE_RESTORATION", l_cleanup, index, id->device_id, "the held request may still be running: nothing is compensated and no final state "
                "is established");
        printf("    [EVIDENCE] the worker of the held request is left running: its handle and storage stay valid until the process ends\n");
        CloseHandle(h);
        if (m.h != INVALID_HANDLE_VALUE) {
            CloseHandle(m.h);
        }
        return TRUE;
    }
    if (completed) {
        comp_ok = holdctl_step(id->net_luid, -HOLDCTL_CMP_OFFSET_NS, &comp);
        holdctl_diag_step(&d, -HOLDCTL_CMP_OFFSET_NS, comp_ok);
    }
    holdctl_diag_anchor(&d, h, id, "P4 after the compensation");
    Sleep(HOLDCTL_CMP_FREE_MS);
    holdctl_diag_anchor(&d, h, id, "P5 after 500 ms with no step");
    stf = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &fin, &info);
    holdctl_print("QUERY at the case's cleanup", stf, info, &fin);
    if (sent) {   /* the request has returned (one that may still run returned above): TRGTTIML0/H0 back to the case's own baseline */
        holdctl_restore_trgttim(h, &creg);
    }
    holdctl_capture(h, &cpost, FALSE);
    differing = holdctl_regs_differing(&creg, &cpost, &compared, &not_applicable, &unmeasured_regs);
    CloseHandle(h);
    if (m.h != INVALID_HANDLE_VALUE) {
        CloseHandle(m.h);
    }
    holdctl_span(&d, 1, 4, &s14);
    holdctl_span(&d, 4, 5, &s45);
    rc = holdctl_rate_consistent(&s01, &s45, part, sizeof(part));
    failed = !comp_ok || (stf == 0 && holdctl_active(&fin)) || rc == 0 || differing > 0;
    unmeasured = stf != 0 || rc < 0 || !s14.hw || !s01.hw || !r01.ok || differing < 0 || unmeasured_regs > 0;
    why[0] = '\0';
    {
        char seg[600];
        sprintf_s(seg, sizeof(seg), "compensation %s; control state %u (QUERY 0x%08lX); after the compensation (P4->P5): %s; ", !completed ? "not needed (no completed step)" :
                  (comp_ok ? "completed" : "FAILED"), fin.state, (unsigned long)stf, part);
        strcat_s(why, sizeof(why), seg);
        if (s14.hw && s01.hw && r01.ok) {
            HOLDCTL_IV net = holdctl_iv_excess(&s14, r01, (double)d.total_ns);
            sprintf_s(seg, sizeof(seg), "net hardware PHC change P1->P4 less the completed steps (%lld ns) and the change the pre-step rate predicts: "
                      "[%.0f, %.0f] ns, required to contain 0 (V2 REGISTER_DERIVED); ", (long long)d.total_ns, net.lo, net.hi);
            strcat_s(why, sizeof(why), seg);
            failed = failed || net.lo > 0.0 || net.hi < 0.0;
        } else {
            sprintf_s(seg, sizeof(seg), "net change P1->P4 not a resolved hardware measurement (V2 sources %s/%s, pre-step rate %s); ", s14.src_i,
                      s14.src_j, r01.ok ? "resolved" : "NOT resolved");
            strcat_s(why, sizeof(why), seg);
        }
        if (differing < 0) {
            sprintf_s(seg, sizeof(seg), "registers unmeasured: own baseline snapshot %s, at cleanup %s", creg.snap_ok ? "read" : "NOT read",
                      cpost.snap_ok ? "read" : "NOT read");
        } else {
            sprintf_s(seg, sizeof(seg), "registers against the case's own baseline before its step: %d of %u compared differing, %u unmeasured, %u not "
                      "applicable", differing, compared, unmeasured_regs, not_applicable);
        }
        strcat_s(why, sizeof(why), seg);
    }
    verdict(failed ? "CLEANUP_FAILED" : (unmeasured ? "INCONCLUSIVE_RESTORATION" : "PASS"), l_cleanup, index, id->device_id, why);
    return FALSE;
}

#endif

/* #505 2026-12-03: every line of the cases that follow CLEANUP, in their order. Release lists them as not exercised; a held request
 * left running lists the ones after it as not exercised */
static const char *const holdctl_new_lines[] = {
    "ACCESS_HOLDCTL",
    "CMP_UNHELD_START", "CMP_UNHELD_STATUS", "CMP_UNHELD_CONTROL", "CMP_UNHELD_EFFECT", "CMP_UNHELD_RUNNING", "CMP_UNHELD_CLEANUP",
    "CMP_HELD_START", "CMP_HELD_STATUS", "CMP_HELD_CONTROL", "CMP_HELD_WORKER", "CMP_HELD_EFFECT", "CMP_HELD_RUNNING", "CMP_HELD_CLEANUP",
    "TEARDOWN_ARMED_OBSERVED", "TEARDOWN_ARMED_CYCLE", "TEARDOWN_ARMED_NEW_CONTEXT", "TEARDOWN_ARMED", "TEARDOWN_ARMED_CLEANUP",
    "TEARDOWN_HOLDING_OBSERVED", "TEARDOWN_HOLDING_CYCLE", "TEARDOWN_HOLDING_WORKER", "TEARDOWN_HOLDING_RESOURCES", "TEARDOWN_HOLDING_NEW_CONTEXT",
    "TEARDOWN_HOLDING", "TEARDOWN_HOLDING_CLEANUP",
    "PAUSE_ARMED_OBSERVED", "PAUSE_ARMED_LIFECYCLE", "PAUSE_ARMED", "PAUSE_ARMED_RESTART", "PAUSE_ARMED_CONSUMED", "PAUSE_ARMED_CLEANUP",
    "PAUSE_HOLDING_OBSERVED", "PAUSE_HOLDING_LIFECYCLE", "PAUSE_HOLDING_OVERLAP", "PAUSE_HOLDING_WORKER", "PAUSE_HOLDING_RESOURCES", "PAUSE_HOLDING",
    "PAUSE_HOLDING_CLEANUP",
};
#define HOLDCTL_NEW_LINES      (sizeof(holdctl_new_lines) / sizeof(holdctl_new_lines[0]))
#define HOLDCTL_NEW_TEARDOWN   14u   /* index of TEARDOWN_ARMED_OBSERVED */

static void run_holdctl_adapter(UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
#ifdef NDEBUG
    static const char *lines[] = { "UNBOUND", "MALFORMED", "ARM", "HOLD", "ONESHOT", "DISARM", "EXPIRY", "ACTIVATE_ARRIVAL", "CLEANUP" };
    unsigned i;

    g_ran++;
    for (i = 0; i < sizeof(lines) / sizeof(lines[0]); i++) {
        verdict("INCONCLUSIVE", lines[i], index, id->device_id,
                "Release build: the #505 Debug-only control is not compiled, so this line is not exercised (never PASS)");
    }
    for (i = 0; i < HOLDCTL_NEW_LINES; i++) {
        verdict("INCONCLUSIVE", holdctl_new_lines[i], index, id->device_id,
                "Release build: the #505 Debug-only control is not compiled, so this line is not exercised (never PASS)");
    }
#else
    char why[512];
    AVB_DEBUG_PHC_HOLD_REQUEST r, base, armed;
    HOLDCTL_PHC_JOB job;
    HANDLE hc, hu;
    LONG st;
    DWORD info;
    INT64 net_ns = 0;   /* sum of the PHC steps that completed; compensated in CLEANUP */
    BOOL armed_ok = FALSE;
    const avb_u32 HOLD_MS = 400u;
    HOLDCTL_STATE pre;
    HOLDCTL_HWREAD pre_hw, pre_hw2;   /* #505 r11: the pre-state PHC as V2 samples with their source, HOLDCTL_RUN_PROBE_MS apart */
    HOLDCTL_HWREAD course_hw;         /* #505 r13: the first REGISTER_DERIVED V2 sample of the idle control (else pre_hw): start of the course */
    HOLDCTL_SPAN course;              /* #505 r13: course_hw -> pre_hw2, before the first mutation of this test */
    BOOL pre_hw_running = FALSE;
    HOLDCTL_DIAG diag;   /* #505 I226 drift diagnosis: evidence only, no verdict */
    OWNED_WORKER held;   /* the held reseed; owned until its completion is established */
    static const char *const outstanding_why = "the held PHC_OFFSET_ADJUST has not completed: another PHC operation would race with it, "
                                               "so this line is not exercised (never PASS)";

    ZeroMemory(&held, sizeof(held));
    g_ran++;
    printf("\n=== %s adapter:%u did=0x%04X luid=0x%016llX caps=0x%08X ===\n", g_case, index, id->device_id, id->net_luid, id->capabilities);
    hc = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
    if (hc == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", "SETUP", index, id->device_id, "no handle could be bound to this adapter (OPEN_ADAPTER_BY_LUID)");
        return;
    }
    {   /* The driver build decides, at run time: Release test builds do not define NDEBUG either (#505 finding), so the
         * compile-time branch above cannot tell a Release driver. A Release driver must refuse the control as an unserved code
         * (negative probe); every other line is then not executable there, never PASS */
        IOCTL_VERSION ver = {0};
        DWORD br = 0;
        if (!DeviceIoControl(hc, IOCTL_AVB_GET_VERSION, &ver, sizeof(ver), &ver, sizeof(ver), &br, NULL)) {
            verdict("BLOCKED", "SETUP", index, id->device_id, "GET_VERSION failed: the driver build (Debug or Release) is unknown");
            CloseHandle(hc);
            return;
        }
        if (!(ver.Flags & AVB_VERSION_FLAG_DEBUG_BUILD)) {
            static const char *lines[] = { "UNBOUND", "MALFORMED", "ARM", "HOLD", "ONESHOT", "DISARM", "EXPIRY", "ACTIVATE_ARRIVAL", "CLEANUP" };
            unsigned i;
            st = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
            sprintf_s(why, sizeof(why), "Release driver (flags 0x%04X): QUERY completed 0x%08lX, required STATUS_INVALID_DEVICE_REQUEST (code not served)",
                      ver.Flags, (unsigned long)st);
            verdict(st == (LONG)STATUS_INVALID_DEVICE_REQUEST ? "PASS" : "FAIL", "RELEASE_ABSENT", index, id->device_id, why);
            for (i = 0; i < sizeof(lines) / sizeof(lines[0]); i++) {
                verdict("INCONCLUSIVE", lines[i], index, id->device_id, "Release driver: the Debug-only control is not served, so this line is not exercised (never PASS)");
            }
            for (i = 0; i < HOLDCTL_NEW_LINES; i++) {
                verdict("INCONCLUSIVE", holdctl_new_lines[i], index, id->device_id, "Release driver: the Debug-only control is not served, so this line is not "
                        "exercised (never PASS)");
            }
            CloseHandle(hc);
            return;
        }
    }
    {   /* #505 r11 idle control, evidence only (no verdict): the same register snapshot and V2 PHC sample, HOLDCTL_IDLE_CONTROL_MS apart
         * with no action of this test in between, before its pre-state. A change the CLEANUP line reports can be set against what changes
         * here without the test; agreement or disagreement is an observation, not a cause */
        HOLDCTL_STATE i0, i1;
        HOLDCTL_HWREAD h0, h1;
        unsigned icmp = 0, ina = 0, ium = 0;
        int idiff;

        holdctl_capture(hc, &i0, FALSE);
        holdctl_hwread(hc, &h0);
        Sleep(HOLDCTL_IDLE_CONTROL_MS);
        holdctl_capture(hc, &i1, FALSE);
        holdctl_hwread(hc, &h1);
        printf("    [EVIDENCE] idle control: %u ms without any action of this test; register differences follow\n", HOLDCTL_IDLE_CONTROL_MS);
        idiff = holdctl_regs_differing(&i0, &i1, &icmp, &ina, &ium);
        printf("    [EVIDENCE] idle control: %d of %u compared snapshot registers differ, %u unmeasured, %u not applicable; GET_TIMESTAMP (no "
               "source) %lld -> %lld; V2 %s -> %s", idiff, icmp, ium, ina, i0.phc, i1.phc, holdctl_src_name(&h0), holdctl_src_name(&h1));
        if (holdctl_hw(&h0) && holdctl_hw(&h1)) {
            double half, wall = holdctl_hw_wall_ns(&h0, &h1, &half), drift = (double)(h1.phc - h0.phc) - wall;
            printf(": PHC change %lld ns over wall %.0f ns +-%.0f ns, drift %+.0f ns (%.1f ppm)\n", h1.phc - h0.phc, wall, half, drift,
                   wall > 0.0 ? drift / wall * 1e6 : 0.0);
        } else {
            printf(": PHC drift not measured (a sample is not REGISTER_DERIVED)\n");
        }
        course_hw = holdctl_hw(&h0) ? h0 : h1;
    }
    holdctl_capture(hc, &pre, TRUE);   /* test-owned pre-state for CLEANUP: register snapshot, a PHC/QPC pair and the PHC rate */
    /* #505 r11: the PHC of the CLEANUP judgement, as V2 samples with their source (the rule of the CMP_* lines since r3): GET_TIMESTAMP
     * reports no source, and on the I219 it gave wall-clock-fallback values (100 ns grid) and register values within one anchor */
    holdctl_hwread(hc, &pre_hw);
    Sleep(HOLDCTL_RUN_PROBE_MS);
    holdctl_hwread(hc, &pre_hw2);
    if (holdctl_hw(&pre_hw) && holdctl_hw(&pre_hw2)) {
        pre_hw_running = (double)(pre_hw2.phc - pre_hw.phc) > holdctl_hw_wall_ns(&pre_hw, &pre_hw2, NULL) / 2.0;
    }
    printf("    [EVIDENCE] pre-state: snapshot %s, PHC %s (%lld), PHC %s\n", pre.snap_ok ? "read" : "NOT read", pre.phc_ok ? "read" : "NOT read",
           pre.phc, pre.phc_running ? "running" : "NOT running (judged as unchanged, not as continuous)");
    printf("    [EVIDENCE] pre-state V2: %s %lld -> %s %lld over %u ms: hardware PHC %s\n", holdctl_src_name(&pre_hw), pre_hw.phc,
           holdctl_src_name(&pre_hw2), pre_hw2.phc, HOLDCTL_RUN_PROBE_MS,
           !(holdctl_hw(&pre_hw) && holdctl_hw(&pre_hw2)) ? "not observable (a sample is not REGISTER_DERIVED)"
           : (pre_hw_running ? "running" : "NOT running (its course predicts no change)"));
    /* #505 r13 (Q 2026-12-05): the PHC course that CLEANUP expects, fixed here from REGISTER_DERIVED V2 samples before the first mutation
     * of this test (the idle control's first REGISTER_DERIVED sample, else pre_hw, to pre_hw2), never from the end value */
    if (!holdctl_hw(&course_hw)) {
        course_hw = pre_hw;
    }
    holdctl_span_hw(&course_hw, &pre_hw2, &course);
    {
        HOLDCTL_IV cr = holdctl_iv_rate(&course);
        printf("    [EVIDENCE] PHC course before the first mutation: V2 %s -> %s, dPHC %.0f ns over wall %.0f ns +-%.0f ns: rate ", course.src_i,
               course.src_j, course.dphc, course.dwall, course.unc);
        if (cr.ok) {
            printf("[%.1f, %.1f] ppm against QPC\n", (cr.lo - 1.0) * 1e6, (cr.hi - 1.0) * 1e6);
        } else {
            printf("NOT resolved (a sample is not REGISTER_DERIVED, or the wall interval reaches 0)\n");
        }
    }
    ZeroMemory(&diag, sizeof(diag));
    printf("    [DIAG] PHC drift diagnosis (#505 plan): anchors of 3 GET_CLOCK_CONFIG + 3 GET_TIMESTAMP reads on this bound handle; neither "
           "reply reports a software fallback; each anchor also takes one V2 cross-timestamp that reports its own sample's source; the extra "
           "reads change the test's timing\n");
    printf("    [DIAG] each anchor also reads one register snapshot (TRGTTIML0/H0, TSAUXC), bracketed by QPC, with its status as returned; "
           "a correlation with a PHC step is not a cause; the pre-test rate lines are evidence only and change no verdict\n");
    holdctl_diag_anchor(&diag, hc, id, "start");

    /* UNBOUND: an unbound handle is refused STATUS_INVALID_DEVICE_STATE with no control-state change */
    hu = open_device(GENERIC_READ | GENERIC_WRITE);
    st = (hu != INVALID_HANDLE_VALUE) ? holdctl(hu, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &r, &info) : (LONG)AVB_NTSTATUS_UNAVAILABLE;
    holdctl_print("ARM on an unbound handle", st, info, &r);
    if (hu != INVALID_HANDLE_VALUE) {
        CloseHandle(hu);
    }
    sprintf_s(why, sizeof(why), "unbound ARM completed 0x%08lX, required STATUS_INVALID_DEVICE_STATE", (unsigned long)st);
    verdict(st == (LONG)STATUS_INVALID_DEVICE_STATE ? "PASS" : "FAIL", "UNBOUND", index, id->device_id, why);

    /* MALFORMED: every refusal before any state change, then a QUERY shows the state unchanged */
    st = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &base, &info);
    holdctl_print("QUERY baseline", st, info, &base);
    if (st != 0 || info != sizeof(base)) {
        sprintf_s(why, sizeof(why), "baseline QUERY completed 0x%08lX with %lu bytes, required STATUS_SUCCESS and %u bytes",
                  (unsigned long)st, (unsigned long)info, (unsigned)sizeof(base));
        verdict("FAIL", "MALFORMED", index, id->device_id, why);
    } else {
        struct { const char *what; avb_u32 version, action, hold, timeout; avb_u64 reserved; DWORD size; LONG want; } cases[] = {
            { "version 3",            AVB_DEBUG_PHC_HOLD_VERSION_2 + 1u, AVB_DEBUG_PHC_HOLD_QUERY, 0u, 0u, 0u, sizeof(r), (LONG)STATUS_REVISION_MISMATCH },
            { "version 2, 144 bytes", AVB_DEBUG_PHC_HOLD_VERSION_2, AVB_DEBUG_PHC_HOLD_QUERY, 0u, 0u, 0u, sizeof(r), (LONG)STATUS_BUFFER_TOO_SMALL },
            /* r8: version 2 is QUERY only. A complete 376-byte ARM that version 1 would accept must be refused, changing nothing */
            { "version 2 ARM, 376 bytes", AVB_DEBUG_PHC_HOLD_VERSION_2, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, 5000u, 0u,
              sizeof(AVB_DEBUG_PHC_HOLD_REQUEST_V2), (LONG)STATUS_INVALID_PARAMETER },
            { "4 bytes short",        AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_QUERY, 0u, 0u, 0u, sizeof(r) - 4, (LONG)STATUS_BUFFER_TOO_SMALL },
            { "unknown action 9",     AVB_DEBUG_PHC_HOLD_VERSION, 9u, 0u, 0u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "reserved_in 1",        AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_QUERY, 0u, 0u, 1u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "ARM hold_ms 0",        AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_ARM, 0u, 5000u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "ARM hold_ms 2001",     AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_ARM, 2001u, 5000u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "ARM timeout 0",        AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, 0u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "ARM timeout 10001",    AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, 10001u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "QUERY with hold_ms 5", AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_QUERY, 5u, 0u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
            { "DISARM with timeout",  AVB_DEBUG_PHC_HOLD_VERSION, AVB_DEBUG_PHC_HOLD_DISARM, 0u, 5u, 0u, sizeof(r), (LONG)STATUS_INVALID_PARAMETER },
        };
        unsigned i, bad = 0;
        char list[256] = "";
        AVB_DEBUG_PHC_HOLD_REQUEST_V2 mr;   /* every row's buffer: large enough for the version-2 row; each row sends only its size */

        for (i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
            ZeroMemory(&mr, sizeof(mr));
            mr.hold.version = cases[i].version;
            mr.hold.action = cases[i].action;
            mr.hold.hold_ms = cases[i].hold;
            mr.hold.arm_timeout_ms = cases[i].timeout;
            mr.hold.reserved_in = cases[i].reserved;
            st = avb_ioctl_ntstatus(hc, IOCTL_AVB_DEBUG_PHC_RESEED_HOLD, &mr, cases[i].size, &mr, cases[i].size, &info);
            printf("    [EVIDENCE] %s: ntstatus=0x%08lX (required 0x%08lX) information=%lu\n", cases[i].what, (unsigned long)st,
                   (unsigned long)cases[i].want, (unsigned long)info);
            if (st != cases[i].want) {
                bad++;
                strcat_s(list, sizeof(list), cases[i].what);
                strcat_s(list, sizeof(list), "; ");
            }
        }
        st = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
        holdctl_print("QUERY after the malformed requests", st, info, &r);
        if (st != 0 || r.arm_id != base.arm_id || r.state != base.state) {
            bad++;
            strcat_s(list, sizeof(list), "state changed or QUERY failed; ");
        }
        sprintf_s(why, sizeof(why), "%u deviation(s) from the required refusals and the unchanged state%s%s", bad, bad ? ": " : "", list);
        verdict(bad == 0 ? "PASS" : "FAIL", "MALFORMED", index, id->device_id, why);
    }

    /* ARM: accepted once with identity and a fresh arm id; a second ARM while ARMED is STATUS_DEVICE_BUSY and changes nothing */
    st = holdctl(hc, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &armed, &info);
    {
        char lbl[64];
        sprintf_s(lbl, sizeof(lbl), "ARM %u ms / %u ms", (unsigned)HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS);
        holdctl_print(lbl, st, info, &armed);
    }
    if (st != 0 || info != sizeof(armed) || armed.state != AVB_DEBUG_PHC_HOLD_ARMED || armed.arm_id == 0 || armed.arm_id == base.arm_id ||
        armed.net_luid != id->net_luid || armed.armed_seq == 0 || armed.hold_ms != HOLD_MS) {
        sprintf_s(why, sizeof(why), "ARM completed 0x%08lX (%lu bytes) state %u arm %llu (before %llu) luid 0x%016llX armed_seq %llu: required "
                  "STATUS_SUCCESS, ARMED, a new arm id, this adapter's LUID", (unsigned long)st, (unsigned long)info, armed.state,
                  armed.arm_id, base.arm_id, armed.net_luid, armed.armed_seq);
        verdict("FAIL", "ARM", index, id->device_id, why);
    } else {
        LONG st2 = holdctl(hc, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &r, &info);
        AVB_DEBUG_PHC_HOLD_REQUEST q;
        LONG stq;
        holdctl_print("second ARM while ARMED", st2, info, &r);
        stq = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q, &info);
        holdctl_print("QUERY after the second ARM", stq, info, &q);
        armed_ok = TRUE;
        if (st2 == (LONG)STATUS_DEVICE_BUSY && stq == 0 && q.arm_id == armed.arm_id && q.state == AVB_DEBUG_PHC_HOLD_ARMED) {
            verdict("PASS", "ARM", index, id->device_id, "ARMED with a new arm id and this adapter's identity; a second ARM was STATUS_DEVICE_BUSY and changed nothing");
        } else {
            sprintf_s(why, sizeof(why), "second ARM completed 0x%08lX (required STATUS_DEVICE_BUSY); afterwards arm %llu state %u (required %llu, ARMED)",
                      (unsigned long)st2, q.arm_id, q.state, armed.arm_id);
            verdict("FAIL", "ARM", index, id->device_id, why);
        }
    }

    /* HOLD: a PHC reseed on its own handle consumes the arm, is observed HOLDING through the control handle, then performs its
     * real write and returns its real result; the markers show hold begin < hold end < write enter < write done */
    if (!armed_ok) {
        verdict("INCONCLUSIVE", "HOLD", index, id->device_id, "no accepted arm (see ARM): the hold cannot be exercised");
    } else {
        HOLDCTL_PHC_JOB start;
        DWORD t0;
        BOOL seen = FALSE, started, late = FALSE, outstanding = FALSE;
        unsigned polls = 0;

        ZeroMemory(&start, sizeof(start));
        start.luid = id->net_luid;
        start.offset_ns = 1000;
        ZeroMemory(&job, sizeof(job));
        holdctl_diag_anchor(&diag, hc, id, "before HOLD step");
        t0 = GetTickCount();
        started = owned_worker_start(&held, holdctl_phc_worker, &start, sizeof(start));
        while (started && GetTickCount() - t0 < HOLDCTL_HOLDING_MS) {
            st = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
            polls++;
            if (st == 0 && r.state == AVB_DEBUG_PHC_HOLD_HOLDING) {
                seen = TRUE;
                holdctl_print("QUERY while the reseed is held", st, info, &r);
                break;
            }
            Sleep(2);
        }
        if (started && owned_worker_wait(&held, HOLDCTL_WORKER_MS) == OWNED_WORKER_RUNNING) {
            late = TRUE;
            printf("    [EVIDENCE] the held PHC_OFFSET_ADJUST did not complete within %u ms; waiting up to %u ms more for it\n",
                   HOLDCTL_WORKER_MS, HOLDCTL_SETTLE_MS);
            outstanding = holdctl_outstanding(&held, HOLDCTL_SETTLE_MS, &net_ns);
        }
        if (started && !outstanding) {
            job = *(const HOLDCTL_PHC_JOB *)owned_worker_result(&held);   /* completed: its storage may be read */
        }
        printf("    [EVIDENCE] held PHC_OFFSET_ADJUST +1000 ns: %s, opened=%d ntstatus=0x%08lX status=0x%X %lu ms; HOLDING observed=%d after %u polls\n",
               !started ? "not started" : (outstanding ? "STILL RUNNING" : (late ? "completed late" : "completed")), job.opened, (unsigned long)job.st,
               job.status, (unsigned long)job.ms, seen, polls);
        if (!late && job.opened && job.st == 0) {
            net_ns += 1000;   /* a late completion was already counted when it was collected */
        }
        holdctl_diag_step(&diag, 1000, job.opened && job.st == 0);
        holdctl_diag_anchor(&diag, hc, id, "after HOLD step (+1000 held)");
        st = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
        holdctl_print("QUERY after the held reseed", st, info, &r);
        if (late) {
            sprintf_s(why, sizeof(why), "the held reseed did not complete within %u ms: %s", HOLDCTL_WORKER_MS,
                      outstanding ? "still running, its effect on the PHC is not established" : "it completed late (see the evidence line)");
            verdict("FAIL", "HOLD", index, id->device_id, why);
        } else if (!started || !seen || !job.opened || job.st != 0 || st != 0 || r.arm_id != armed.arm_id || r.state != AVB_DEBUG_PHC_HOLD_RELEASED ||
            r.holds_completed != armed.holds_completed + 1 || r.phc_source != AVB_DEBUG_PHC_HOLD_SRC_PHC_OFFSET_ADJUST || r.phc_rc != 0 ||
            !(r.armed_seq < r.hold_begin_seq && r.hold_begin_seq < r.hold_end_seq && r.hold_end_seq < r.phc_write_enter_seq &&
              r.phc_write_enter_seq < r.phc_write_done_seq) || r.hold_elapsed_us < HOLD_MS * 900u) {
            sprintf_s(why, sizeof(why), "HOLDING seen %d, reseed ntstatus 0x%08lX, state %u, holds %u (before %u), src %u, rc %d, markers %llu<%llu<%llu<%llu<%llu, "
                      "elapsed %u us: required HOLDING observed, STATUS_SUCCESS, RELEASED, +1 hold, PHC_OFFSET_ADJUST, rc 0, strictly ordered markers, "
                      ">= %u us", seen, (unsigned long)job.st, r.state, r.holds_completed, armed.holds_completed, r.phc_source, r.phc_rc, r.armed_seq,
                      r.hold_begin_seq, r.hold_end_seq, r.phc_write_enter_seq, r.phc_write_done_seq, r.hold_elapsed_us, HOLD_MS * 900u);
            verdict("FAIL", "HOLD", index, id->device_id, why);
        } else {
            sprintf_s(why, sizeof(why), "held %u us, observed HOLDING through an independent handle, then the real write completed STATUS_SUCCESS "
                      "(markers %llu<%llu<%llu<%llu<%llu)", r.hold_elapsed_us, r.armed_seq, r.hold_begin_seq, r.hold_end_seq, r.phc_write_enter_seq,
                      r.phc_write_done_seq);
            verdict("PASS", "HOLD", index, id->device_id, why);
        }
    }

    /* ONESHOT: the consumed arm does not hold a second reseed */
    if (!armed_ok) {
        verdict("INCONCLUSIVE", "ONESHOT", index, id->device_id, "no accepted arm (see ARM)");
    } else if (holdctl_outstanding(&held, 0, &net_ns)) {
        verdict("INCONCLUSIVE", "ONESHOT", index, id->device_id, outstanding_why);
    } else {
        AVB_DEBUG_PHC_HOLD_REQUEST before;
        LONG stb = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &before, &info);
        BOOL ok = holdctl_step(id->net_luid, -1000, &job);
        if (ok) {
            net_ns -= 1000;
        }
        holdctl_diag_step(&diag, -1000, ok);
        holdctl_diag_anchor(&diag, hc, id, "after ONESHOT step (-1000)");
        st = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
        holdctl_print("QUERY after a second reseed", st, info, &r);
        sprintf_s(why, sizeof(why), "second reseed ntstatus 0x%08lX in %lu ms; holds %u -> %u, state %u -> %u, write marker %llu -> %llu",
                  (unsigned long)job.st, (unsigned long)job.ms, before.holds_completed, r.holds_completed, before.state, r.state,
                  before.phc_write_done_seq, r.phc_write_done_seq);
        verdict(stb == 0 && st == 0 && ok && r.holds_completed == before.holds_completed && r.state == before.state &&
                r.phc_write_done_seq == before.phc_write_done_seq ? "PASS" : "FAIL", "ONESHOT", index, id->device_id, why);
    }

    /* DISARM: an unused arm is cancelled (IDLE) and holds nothing; a DISARM in a terminal or IDLE state is a no-op */
    if (holdctl_outstanding(&held, 0, &net_ns)) {
        verdict("INCONCLUSIVE", "DISARM", index, id->device_id, outstanding_why);
    } else {
        AVB_DEBUG_PHC_HOLD_REQUEST a, d, q;
        LONG sta = holdctl(hc, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &a, &info);
        LONG std = holdctl(hc, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);
        BOOL ok;
        LONG std2, stq;
        holdctl_diag_anchor(&diag, hc, id, "before DISARM step");
        ok = holdctl_step(id->net_luid, 1000, &job);
        if (ok) {
            net_ns += 1000;
        }
        holdctl_diag_step(&diag, 1000, ok);
        holdctl_diag_anchor(&diag, hc, id, "after DISARM step (+1000)");
        std2 = holdctl(hc, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &q, &info);
        stq = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q, &info);
        holdctl_print("ARM", sta, info, &a);
        holdctl_print("DISARM", std, info, &d);
        holdctl_print("QUERY after DISARM, a reseed and a second DISARM", stq, info, &q);
        sprintf_s(why, sizeof(why), "ARM 0x%08lX, DISARM 0x%08lX -> state %u, reseed 0x%08lX, second DISARM 0x%08lX, holds %u -> %u, state %u",
                  (unsigned long)sta, (unsigned long)std, d.state, (unsigned long)job.st, (unsigned long)std2, a.holds_completed,
                  q.holds_completed, q.state);
        verdict(sta == 0 && std == 0 && d.state == AVB_DEBUG_PHC_HOLD_IDLE && ok && std2 == 0 && stq == 0 &&
                q.holds_completed == a.holds_completed && q.state == AVB_DEBUG_PHC_HOLD_IDLE ? "PASS" : "FAIL", "DISARM", index, id->device_id, why);
    }

    /* EXPIRY: an unused arm expires at arm_timeout_ms and holds nothing afterwards */
    if (holdctl_outstanding(&held, 0, &net_ns)) {
        verdict("INCONCLUSIVE", "EXPIRY", index, id->device_id, outstanding_why);
    } else {
        AVB_DEBUG_PHC_HOLD_REQUEST a, q;
        LONG sta = holdctl(hc, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, 300u, &a, &info);
        LONG stq;
        BOOL ok;
        holdctl_diag_anchor(&diag, hc, id, "EXPIRY wait begins");
        Sleep(800);
        stq = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q, &info);
        holdctl_print("QUERY 800 ms after ARM (timeout 300 ms)", stq, info, &q);
        holdctl_diag_anchor(&diag, hc, id, "EXPIRY wait ended, before step");
        ok = holdctl_step(id->net_luid, -1000, &job);
        if (ok) {
            net_ns -= 1000;
        }
        holdctl_diag_step(&diag, -1000, ok);
        holdctl_diag_anchor(&diag, hc, id, "after EXPIRY step (-1000)");
        sprintf_s(why, sizeof(why), "ARM 0x%08lX; 800 ms later state %u (required EXPIRED), reseed 0x%08lX in %lu ms, holds %u -> %u",
                  (unsigned long)sta, q.state, (unsigned long)job.st, (unsigned long)job.ms, a.holds_completed, q.holds_completed);
        {
            AVB_DEBUG_PHC_HOLD_REQUEST q2;
            LONG stq2 = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q2, &info);
            verdict(sta == 0 && stq == 0 && q.state == AVB_DEBUG_PHC_HOLD_EXPIRED && ok && stq2 == 0 && q2.holds_completed == a.holds_completed &&
                    q2.state == AVB_DEBUG_PHC_HOLD_EXPIRED ? "PASS" : "FAIL", "EXPIRY", index, id->device_id, why);
        }
    }

    /* ACTIVATE_ARRIVAL (TAS adapters): an ACTIVATE that arrives while armed is recorded with its op id and result. A zero
     * metadata pair is refused STATE_CONFLICT before any write (#352 R1 L6), so nothing to restore; no commit marker */
    if (!(id->capabilities & INTEL_CAP_TSN_TAS)) {
        printf("[SKIP_UNSUPPORTED] %s-ACTIVATE_ARRIVAL/adapter:%u did=0x%04X: adapter does not advertise INTEL_CAP_TSN_TAS\n", g_case, index,
               id->device_id);
    } else if (holdctl_outstanding(&held, 0, &net_ns)) {
        verdict("INCONCLUSIVE", "ACTIVATE_ARRIVAL", index, id->device_id, outstanding_why);
    } else {
        AVB_DEBUG_PHC_HOLD_REQUEST a, q, d;
        AVB_TAS_OP_REQUEST op;
        QUERY_READ qr;
        long long phc = 0;
        HANDLE ha = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
        LONG sta = holdctl(hc, AVB_DEBUG_PHC_HOLD_ARM, HOLD_MS, HOLDCTL_ARM_TIMEOUT_MS, &a, &info);
        LONG stact = (LONG)AVB_NTSTATUS_UNAVAILABLE, stq;
        DWORD ainfo = 0;

        ZeroMemory(&op, sizeof(op));
        if (ha != INVALID_HANDLE_VALUE && read_phc(ha, &phc)) {
            query(ha, &qr);
            build_op(&op, id->net_luid, &qr.q, (phc + BASE_LEAD_NS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS, 1522u);
            op.expected_generation = 0;   /* zero pair: STATE_CONFLICT before any write */
            stact = avb_ioctl_ntstatus(ha, IOCTL_AVB_TAS_ACTIVATE, &op, sizeof(op), &op, sizeof(op), &ainfo);
        }
        printf("    [EVIDENCE] ACTIVATE (zero metadata) op=0x%016llX: ntstatus=0x%08lX information=%lu\n", op.client_op_id,
               (unsigned long)stact, (unsigned long)ainfo);
        if (ha != INVALID_HANDLE_VALUE) {
            CloseHandle(ha);
        }
        stq = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q, &info);
        holdctl_print("QUERY after the ACTIVATE", stq, info, &q);
        (void)holdctl(hc, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);
        sprintf_s(why, sizeof(why), "ARM 0x%08lX, ACTIVATE 0x%08lX; arrival %llu (armed %llu), op 0x%016llX (sent 0x%016llX), result 0x%X, commit %llu: "
                  "required arrival after ARM, this op id, STATE_CONFLICT (12), no commit", (unsigned long)sta, (unsigned long)stact,
                  q.activate_arrival_seq, q.armed_seq, q.activate_op_id, op.client_op_id, q.activate_result, q.activate_commit_seq);
        verdict(sta == 0 && stact == (LONG)STATUS_INVALID_DEVICE_STATE && stq == 0 && q.arm_id == a.arm_id && q.activate_arrival_seq > q.armed_seq &&
                q.activate_op_id == op.client_op_id && q.activate_result == AVB_TAS_ACT_STATE_CONFLICT && q.activate_commit_seq == 0 ? "PASS" : "FAIL",
                "ACTIVATE_ARRIVAL", index, id->device_id, why);
    }

    /* CLEANUP (test-owned): compensate the PHC steps, disarm, write back TRGTTIML0/H0 changed by them, then verify independently against the hardware and the driver:
     * every snapshot register read VALID before and after unchanged, the PHC on its course from before the first mutation plus the
     * completed own steps (within 1 ms; #505 r13), and a
     * readable control state that is neither ARMED nor HOLDING. A measured deviation is CLEANUP_FAILED; anything not measured is
     * INCONCLUSIVE, never PASS (the step sum alone proves no restoration). While an operation of this test may still be running
     * nothing is compensated and no final state is established: INCONCLUSIVE_RESTORATION, with what was measured */
    {
        BOOL comp = TRUE, failed = FALSE, unmeasured = FALSE;
        const BOOL unsettled = holdctl_outstanding(&held, HOLDCTL_WORKER_MS, &net_ns);
        LONG stq;
        HOLDCTL_STATE post;
        HOLDCTL_HWREAD post_hw;
        BOOL hw_pair;
        TAS_ACT_PHC_FACT phc;
        long long wall_ns = 0;
        LARGE_INTEGER freq;
        unsigned compared = 0, not_applicable = 0, unmeasured_regs = 0;
        int differing;
        char part[160];

        holdctl_diag_anchor(&diag, hc, id, "before cleanup compensation");
        if (unsettled) {
            printf("    [DIAG] cleanup compensation: not sent, a PHC_OFFSET_ADJUST of this test may still be running\n");
        } else if (net_ns != 0) {
            INT64 comp_ns = -net_ns;
            comp = holdctl_step(id->net_luid, comp_ns, &job);
            if (comp) {
                net_ns = 0;
            }
            holdctl_diag_step(&diag, comp_ns, comp);
            printf("    [DIAG] cleanup compensation %+lld ns: %s\n", (long long)comp_ns, comp ? "completed" : "FAILED");
        } else {
            printf("    [DIAG] cleanup compensation: none needed (net of the completed steps 0 ns)\n");
        }
        holdctl_diag_anchor(&diag, hc, id, "end (after compensation)");
        holdctl_diag_total(&diag);
        (void)holdctl(hc, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &r, &info);
        stq = holdctl(hc, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
        holdctl_print("QUERY at cleanup", stq, info, &r);
        if (!unsettled) {
            holdctl_restore_trgttim(hc, &pre);   /* #505 r4: after the last PHC step of this test, before the independent verification */
        } else {
            printf("    [EVIDENCE] TRGTTIML0/H0 not restored: a PHC_OFFSET_ADJUST of this test may still be running and change them again\n");
        }
        holdctl_capture(hc, &post, FALSE);
        holdctl_hwread(hc, &post_hw);   /* #505 r11 */
        differing = holdctl_regs_differing(&pre, &post, &compared, &not_applicable, &unmeasured_regs);
        QueryPerformanceFrequency(&freq);
        wall_ns = (long long)((double)(post.qpc.QuadPart - pre.qpc.QuadPart) * 1e9 / (double)freq.QuadPart);
        printf("    [EVIDENCE] GET_TIMESTAMP across the test (no source; not judged): before=%lld after=%lld wallNs=%lld drift=%lld ns\n", pre.phc,
               post.phc, wall_ns, (post.phc - pre.phc) - wall_ns);
        /* #505 r13 (Q 2026-12-05): the PHC at the end must follow its course, measured before the first mutation of this test (rate
         * course_hw -> pre_hw2), plus the completed own steps (net_ns); the additional deviation must stay within 1 ms (tolerance
         * unchanged). A PHC that did not run before (e.g. #389) has a course of no change. Every uncertainty enters: the course rate
         * from its QPC brackets (holdctl_iv_rate), the test span from its own (holdctl_iv_wall); the whole deviation interval decides
         * (holdctl_phc_course). Judged only from V2 samples that are REGISTER_DERIVED at the course start, pre_hw, pre_hw2 and at the end
         * (r11); otherwise the hardware PHC is not measured (INCONCLUSIVE, never PASS). Constant rate across the test is the course's
         * premise; a measured violation of it is a deviation, never fitted to the end value */
        {
            HOLDCTL_SPAN test_span;
            HOLDCTL_IV rate = holdctl_iv_rate(&course), dev;

            holdctl_span_hw(&pre_hw, &post_hw, &test_span);
            hw_pair = course.hw && test_span.hw && holdctl_hw(&pre_hw2);
            dev = holdctl_iv_excess(&test_span, rate, (double)net_ns);
            dev.ok = dev.ok && hw_pair;
            phc = holdctl_phc_course(dev, (double)HOLDCTL_PHC_TOLERANCE_NS);
            wall_ns = test_span.ok ? (long long)test_span.dwall : 0;
            printf("    [EVIDENCE] PHC across the test: %s (V2 %s/%s before=%lld after=%lld: dPHC %.0f ns over wall %.0f ns +-%.0f ns; completed own "
                   "steps %lld ns; course rate %s [%.1f, %.1f] ppm from V2 %s/%s; additional deviation [%.0f, %.0f] ns, tolerance %lld ns; "
                   "drift against wall time %lld ns, not judged)\n",
                   tas_act_phc_name(phc), test_span.src_i, test_span.src_j, pre_hw.phc, post_hw.phc, test_span.dphc, test_span.dwall,
                   test_span.unc, (long long)net_ns, rate.ok ? "resolved" : "NOT resolved", rate.ok ? (rate.lo - 1.0) * 1e6 : 0.0,
                   rate.ok ? (rate.hi - 1.0) * 1e6 : 0.0, course.src_i, course.src_j, dev.ok ? dev.lo : 0.0, dev.ok ? dev.hi : 0.0,
                   (long long)HOLDCTL_PHC_TOLERANCE_NS, (post_hw.phc - pre_hw.phc) - wall_ns);
        }

        why[0] = '\0';
        if (unsettled) {
            strcat_s(why, sizeof(why), "a PHC_OFFSET_ADJUST (+1000 ns) of this test may still be running: not compensated; measured so far: ");
        }
        if (!comp || net_ns != 0) {
            failed = TRUE;
            sprintf_s(part, sizeof(part), "PHC compensation step failed (net %lld ns); ", (long long)net_ns);
            strcat_s(why, sizeof(why), part);
        }
        if (differing < 0) {
            unmeasured = TRUE;
            strcat_s(why, sizeof(why), "registers not measured (snapshot unavailable before or after); ");
        } else {
            sprintf_s(part, sizeof(part), "%d of %u compared snapshot registers differ, %u unmeasured, %u not applicable; ", differing, compared,
                      unmeasured_regs, not_applicable);
            strcat_s(why, sizeof(why), part);
            failed = failed || differing != 0;
            unmeasured = unmeasured || unmeasured_regs != 0;
        }
        if (phc == TAS_ACT_PHC_UNMEASURED) {
            unmeasured = TRUE;
            strcat_s(why, sizeof(why), "PHC against its course not measured or not resolved; ");
        } else {
            sprintf_s(part, sizeof(part), "PHC %s; ", tas_act_phc_name(phc));
            strcat_s(why, sizeof(why), part);
            failed = failed || phc != TAS_ACT_PHC_CONTINUOUS;
        }
        if (stq != 0) {
            unmeasured = TRUE;
            sprintf_s(part, sizeof(part), "control state not readable (QUERY 0x%08lX)", (unsigned long)stq);
            strcat_s(why, sizeof(why), part);
        } else {
            sprintf_s(part, sizeof(part), "control state %u", r.state);
            strcat_s(why, sizeof(why), part);
            failed = failed || r.state == AVB_DEBUG_PHC_HOLD_ARMED || r.state == AVB_DEBUG_PHC_HOLD_HOLDING;
        }
        {
            static const char *const tags[] = { "PASS", "CLEANUP_FAILED", "INCONCLUSIVE", "INCONCLUSIVE_RESTORATION" };   /* HOLDCTL_CLEANUP */
            verdict(tags[holdctl_cleanup(!unsettled, failed, unmeasured)], "CLEANUP", index, id->device_id, why);
        }
    }

    /* #505 2026-12-03: the new cases follow CLEANUP and do not depend on its result; each establishes its own prerequisites */
    holdctl_access(index, id);
    {
        const BOOL earlier_running = !owned_worker_release(&held);

        if (earlier_running) {
            printf("    [EVIDENCE] the worker of the held PHC_OFFSET_ADJUST is left running: its handle and storage stay valid until the process ends\n");
        }
        CloseHandle(hc);   /* no bound handle of this test may hold the adapter context across the comparison's or teardown cases' detach */
        if (earlier_running) {
            /* another PHC operation or a NIC cycle now would race with the earlier reseed, not exercise the case's own */
            unsigned k;

            for (k = 1; k < HOLDCTL_NEW_LINES; k++) {
                verdict("INCONCLUSIVE", holdctl_new_lines[k], index, id->device_id, "an earlier PHC_OFFSET_ADJUST of this test is still running (see "
                        "HOLD): the case cannot be separated from it, so it is not exercised (never PASS)");
            }
        } else if ((void)holdctl_compare(index, id, FALSE), holdctl_compare(index, id, TRUE)) {   /* the unheld request is synchronous */
            unsigned k;

            for (k = HOLDCTL_NEW_TEARDOWN; k < HOLDCTL_NEW_LINES; k++) {
                verdict("INCONCLUSIVE", holdctl_new_lines[k], index, id->device_id, "the held PHC_OFFSET_ADJUST of CMP_HELD is still running: a NIC "
                        "cycle or a filter restart now would act under it, not under the case's own arm, so it is not exercised (never PASS)");
            }
        } else {
            holdctl_teardown_armed(index, id);
            holdctl_teardown_holding(index, id);
            holdctl_pause_armed(index, id);   /* #505 2026-12-07: Pause and Restart without detach */
            holdctl_pause_holding(index, id);   /* #505 2026-12-07: the same during the case's own active hold */
        }
    }
#endif
}

/* ---- --metadata-events, TC-TASACT-META-005 (#369): see the exception at m5_restore ---- */
#ifndef NDEBUG
#define M6_WORKER_MS      ((unsigned)AVB_PARAM_TASACT_M6_WORKER_MS)                  /* META-006: the end of the thread that calls the abort path */

static QUERY_READ g_m5_qr, g_m5_qj;   /* under the deviation: the oracle's reference, the judged query */

static void m5_observe(void *ctx)
{
    M5_RUN *r = (M5_RUN *)ctx;

    r->bst = m5_access(r->m.handle, IOCTL_AVB_READ_REGISTER, r->offset, &r->back);
    query(r->m.handle, &g_m5_qr);   /* the deviation is there before it */
    query(r->m.handle, &g_m5_qj);
}

static DWORD WINAPI m6_abort_worker(LPVOID p)
{
    M5_RUN *r = *(M5_RUN **)p;

    r->abort_tid = GetCurrentThreadId();
    r->abort_begin = InterlockedIncrement(&r->seq);
    m5_abort();   /* what the console handler calls */
    return 0;
}

/** META-006: only with the deviation confirmed, a second thread runs the abort path. It stays registered until its end was seen */
static void m6_observe(void *ctx)
{
    M5_RUN *r = (M5_RUN *)ctx;
    OWNED_OP *op;

    m5_observe(ctx);
    if (r->wst != 0 || r->bst != 0 || r->back != r->deviated || !query_valid(&g_m5_qr) || g_m5_qr.q.regs.endqt[3] != r->deviated ||
        !query_valid(&g_m5_qj) || g_m5_qj.q.regs.endqt[3] != r->deviated) {
        return;   /* not confirmed: the case restores as usual */
    }
    op = owned_op_new(&g_ops, r->luid);
    r->programmatic = TRUE;
    if (op != NULL && owned_worker_start(&op->worker, m6_abort_worker, &r, sizeof(r))) {
        (void)owned_worker_wait(&op->worker, M6_WORKER_MS);
    }
}

/* Counted instead of sent: a further change of the same record after the abort must not get here */
static volatile LONG g_m6_counted;
static void m6_count_write(void *ctx) { (void)ctx; InterlockedIncrement(&g_m6_counted); }
static LONG m6_count_restore(void *ctx) { (void)ctx; InterlockedIncrement(&g_m6_counted); return OWNED_MUT_NONE; }
#endif

static const char *const m5_lines[] = { "REG_RESTORE", "HANDLE", "DEVIATION", "GENERATION", "R2", "ORACLE_SLOT", "ORACLE_NEXT", "CONTROL", "GENERATION_RESTORED",
                                        "ORACLE_RESTORED_SLOT", "ORACLE_RESTORED_NEXT" };
static const char *const m6_lines[] = { "REG_RESTORE", "HANDLE", "DEVIATION", "ABORT_ORDER", "ABORT_ONE", "NO_REWRITE", "ABORT_SETTLED", "GENERATION_RESTORED", "CONTROL" };

static const char *const m7_lines[] = { "CONTROL_BEFORE", "LINK_EVENT", "CONTEXT", "BEFORE_BASET", "PAST_BASET", "LINK_RESTORE" };

static void m5_not_run(const char *tag, UINT32 index, avb_u16 did, const char *reason)
{
    const char *const *lines = g_meta_case == 7 ? m7_lines : (g_meta_case == 6 ? m6_lines : m5_lines);
    unsigned k, n = g_meta_case == 7 ? (unsigned)(sizeof(m7_lines) / sizeof(m7_lines[0])) :
                    (g_meta_case == 6 ? (unsigned)(sizeof(m6_lines) / sizeof(m6_lines[0])) : (unsigned)(sizeof(m5_lines) / sizeof(m5_lines[0])));

    for (k = 0; k < n; k++) {
        verdict(tag, lines[k], index, did, reason);
    }
}

#ifndef NDEBUG
/** The compared registers and the transmit mode of two replies, ENDQT3 excepted */
static BOOL m5_others_equal(const AVB_TAS_REGS *a, const AVB_TAS_REGS *b)
{
    return memcmp(a->stqt, b->stqt, sizeof(a->stqt)) == 0 && memcmp(a->endqt, b->endqt, 3 * sizeof(a->endqt[0])) == 0 &&
           a->qbvcyclet == b->qbvcyclet && a->tqavctrl == b->tqavctrl;
}

/** This case's commit: the bound adapter, its epoch and expected_generation + 1, observable, its bracket before BaseT */
static BOOL m5_mine(const QUERY_READ *r, const AVB_TAS_OP_REQUEST *op, const AVB_ADAPTER_IDENTITY_REQUEST *id)
{
    return query_readable(r) && tas_status_observable(TRUE, &r->q) && r->q.net_luid == id->net_luid && r->q.device_id == id->device_id &&
           op->context_epoch != 0 && op->expected_generation != 0 && r->q.context_epoch == op->context_epoch &&
           r->q.generation == op->expected_generation + 1 && r->q.phc_after_ns < op->schedule.base_time_ns;
}

/** The retained record of the guard's reply, unchanged */
static BOOL m5_record(const QUERY_READ *r, const QUERY_READ *guard, const AVB_TAS_OP_REQUEST *op)
{
    return memcmp(&r->q.current, &op->schedule, sizeof(op->schedule)) == 0 && r->q.next_commit.state == AVB_TAS_COMMIT_NONE &&
           r->q.current_commit.phc_before_commit_ns == guard->q.current_commit.phc_before_commit_ns &&
           r->q.current_commit.phc_after_commit_ns == guard->q.current_commit.phc_after_commit_ns;
}

static BOOL m5_r1(const QUERY_READ *r)
{
    return r->q.current_status == AVB_TAS_ST_PENDING && r->q.current_reasons == 0 && r->q.next_status == AVB_TAS_ST_NONE && r->q.next_reasons == 0 &&
           r->q.current_commit.state == AVB_TAS_COMMIT_RETAINED;
}

static BOOL m5_r2(const QUERY_READ *r)
{
    return r->q.current_status == AVB_TAS_ST_INCONSISTENT && r->q.current_reasons == AVB_TAS_SLOT_RSN_WINDOW_MISMATCH &&
           r->q.next_status == AVB_TAS_ST_UNKNOWN && r->q.next_reasons == AVB_TAS_SLOT_RSN_SLOT_UNATTRIBUTED &&
           r->q.current_commit.state == AVB_TAS_COMMIT_HW_MISMATCH;
}
#endif

#ifndef NDEBUG
/** TC-TASACT-META-006 (#369, PR #524 review): the abort path after the write ended. Each line is its own measurement. It shows neither an abort
 *  before or during the write (TC-MOCK-077) nor the delivery of a Windows console signal or the end of a process */
static void m6_judge(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, M5_RUN *run, BOOL deviation, LONG restored,
                     const AVB_TAS_OP_REQUEST *op, const QUERY_READ *qg, const QUERY_READ *qj, const QUERY_READ *qc)
{
    BOOL called = run->abort_begin != 0, ended = called && InterlockedCompareExchange(&run->abort, 0, 0) != 0 &&
                  owned_ops_settled(&g_ops, id->net_luid, 0), open = m5_pending(id->net_luid), again = FALSE, control, r1;
    LONG outcome = run->abort - 1;
    volatile BOOL issued = FALSE;
    QUERY_READ qd;
    char why[800];

    printf("    [EVIDENCE] META-006 order: write ended %ld, abort called %ld, restoration began %ld and ended %ld; threads: write %lu, abort %lu, "
           "restoration %lu; writes %ld, restorations %ld; abort outcome %ld (2: restored after the end of the write), its thread %s\n",
           run->write_end, run->abort_begin, run->restore_begin, run->restore_end, run->write_tid, run->abort_tid, run->restore_tid, run->writes,
           run->restores, outcome, ended ? "ended" : (called ? "NOT seen to end" : "not started"));
    sprintf_s(why, sizeof(why), "required: write ended < abort called < restoration began < restoration ended, outcome restored; observed %ld, %ld, %ld, %ld, "
              "outcome %ld%s", run->write_end, run->abort_begin, run->restore_begin, run->restore_end, outcome,
              deviation ? (ended ? "" : "; the abort path was not seen to end") : "; the deviation is not established (see DEVIATION)");
    verdict(!deviation || !ended ? "INCONCLUSIVE" : (run->write_end != 0 && run->write_end < run->abort_begin && run->abort_begin < run->restore_begin &&
            run->restore_begin < run->restore_end && outcome == OWNED_ABORT_RESTORED ? "PASS" : "FAIL"), "ABORT_ORDER", index, id->device_id, why);
    sprintf_s(why, sizeof(why), "required: one restoration, by the abort's thread, not by the writer's; observed %ld by thread %lu (abort %lu, writer %lu), the "
              "case took result %ld over", run->restores, run->restore_tid, run->abort_tid, run->write_tid, restored);
    verdict(!deviation || !ended ? "INCONCLUSIVE" : (run->restores == 1 && run->restore_tid == run->abort_tid && run->restore_tid != run->write_tid &&
            restored == run->m.restored ? "PASS" : "FAIL"), "ABORT_ONE", index, id->device_id, why);

    /* A further change of the same record, its register accesses replaced by counters: refused, and nothing is sent even if it were not */
    if (ended && !open) {
        run->m.write = m6_count_write;
        run->m.observe = m6_count_write;
        run->m.restore = m6_count_restore;
        InterlockedExchange(&g_m6_counted, 0);
        (void)owned_mutation_run(&run->m, M5_ABORT_MS, &issued);
        again = TRUE;
    }
    query(h, &qd);
    sprintf_s(why, sizeof(why), "deviation writes sent %ld (required 1); a further change after the abort: %s, %ld calls (required: refused, 0; counted, no register "
              "access); ENDQT3 in the two queries after the restoration 0x%08X and 0x%08X (raw 0x%08X)", run->writes, !again ? "not tried" :
              (issued ? "ISSUED" : "refused"), g_m6_counted, qc->q.regs.endqt[3], qd.q.regs.endqt[3], run->raw);
    verdict(!deviation || !again || !query_valid(qc) || !query_valid(&qd) ? "INCONCLUSIVE" : (run->writes == 1 && !issued && g_m6_counted == 0 &&
            qc->q.regs.endqt[3] == run->raw && qd.q.regs.endqt[3] == run->raw ? "PASS" : "FAIL"), "NO_REWRITE", index, id->device_id, why);
    verdict(ended && !open ? "PASS" : (called || open ? "INCONCLUSIVE_RESTORATION" : "INCONCLUSIVE"), "ABORT_SETTLED", index, id->device_id,
            ended && !open ? "the abort's thread ended and no deviation or restoration is open before the cleanup" :
            (called || open ? "not seen to end: CLEANUP and RESTORE cannot pass" : "the abort path was not called"));
    meta_line("GENERATION_RESTORED", index, id->device_id, qg, &qd, 0, "the deviation and its restoration by the abort path");
    control = restored == M5_RESTORE_VERIFIED && m5_mine(&qd, op, id) && qd.q.regs.endqt[3] == qg->q.regs.endqt[3] && m5_others_equal(&qd.q.regs, &qg->q.regs);
    r1 = control && m5_r1(&qd) && m5_record(&qd, qg, op);
    sprintf_s(why, sizeof(why), "required 3/0x0, next 1/0x0, commit 2 with the committed schedule and bracket; observed %u/0x%X next %u/0x%X commit %u, ENDQT3 0x%08X "
              "(under the deviation 0x%08X)%s", qd.q.current_status, qd.q.current_reasons, qd.q.next_status, qd.q.next_reasons, qd.q.current_commit.state,
              qd.q.regs.endqt[3], qj->q.regs.endqt[3], control ? "" : "; the restored state before BaseT is not established");
    verdict(!control ? "INCONCLUSIVE" : (r1 ? "PASS" : "FAIL"), "CONTROL", index, id->device_id, why);
}
#endif

#ifndef NDEBUG
/* ---- --metadata-events, TC-TASACT-META-007 (#350, #362): a link change without a detach under a retained schedule ----
 * The MDIO auto-negotiation restart was approved by Q on 2026-11-26 for this case: one write per execution (BMCR | restart), with #472's PHY
 * identification, binding proof, guards and restoration rules; no PHY reset, no power-down, no other register write, no driver change.
 * Requirement (#362 ADR-TSN-002, lifecycle table: link change, "report unknown until re-established"; #365 12.4 S1, 12.10): after an attributed
 * link change both slots are UNKNOWN with EVENT_UNRECONCILED, before and after BaseT. PENDING before BaseT, or only LINK_EVENTS_UNOBSERVED past it,
 * is the predicted defect. Nothing is judged without an attributed event (the transition seen by the OS, one context, no PHC reset). */
#define M7_LEAD_NS        (40LL * NS_PER_SEC)     /* BaseT ahead of the commit: the change and the samples after it fit before BaseT */
#define M7_MARGIN_NS      (35LL * NS_PER_SEC)     /* PHC before BaseT immediately before the MDIO write, measured */
#define M7_PERIOD_MS      20
#define M7_BASELINE_MS    500
#define M7_DOWN_BOUND_MS  AVB_PARAM_TASACT_M7_DOWN_BOUND_MS                   /* from the write: the OS must report the link down */
#define M7_UP_BOUND_MS    AVB_PARAM_TASACT_M7_UP_BOUND_MS                   /* from the link-down: the OS must report it up */
#define M7_STABLE_MS      AVB_PARAM_TASACT_M7_STABLE_MS                    /* unchanged OS state after the link is back */
#define M7_PAST_BOUND_MS  AVB_PARAM_TASACT_M7_PAST_BOUND_MS                   /* wait for the PHC one cycle past BaseT */
#define M7_MAX_SAMPLES    6000
C_ASSERT(EV_IF_CONNECTED == MediaConnectStateConnected && EV_IF_DISCONNECTED == MediaConnectStateDisconnected);

typedef struct {
    EV_SAMPLE os;                  /* OS reading, query, OS reading */
    BOOL valid;                    /* a complete reply for this adapter */
    BOOL regs_same;                /* the compared schedule registers as in the guard's reply */
    AVB_TAS_QUERY_HW_REQUEST q;
} M7_SAMPLE;

static M7_SAMPLE g_m7[M7_MAX_SAMPLES + 2];

static double m7_ms(void)
{
    LARGE_INTEGER f, c;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&c);
    return (double)c.QuadPart * 1000.0 / (double)f.QuadPart;
}

static DWORD m7_if(avb_u64 luid, MIB_IF_ROW2 *row)
{
    ZeroMemory(row, sizeof(*row));
    row->InterfaceLuid.Value = luid;
    return GetIfEntry2(row);
}

static void m7_sample(HANDLE h, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qg, M7_SAMPLE *s)
{
    MIB_IF_ROW2 a, b;
    QUERY_READ q;

    ZeroMemory(s, sizeof(*s));
    s->os.t0 = m7_ms();
    s->os.e1 = m7_if(id->net_luid, &a);
    s->os.t1 = m7_ms();
    query(h, &q);
    s->os.t2 = m7_ms();
    s->os.e2 = m7_if(id->net_luid, &b);
    s->os.t3 = m7_ms();
    s->os.s1 = (int)a.MediaConnectState;
    s->os.s2 = (int)b.MediaConnectState;
    s->os.tx1 = a.TransmitLinkSpeed;
    s->os.tx2 = b.TransmitLinkSpeed;
    s->os.qstatus = q.status;
    s->os.qgot = q.got;
    s->valid = query_readable(&q) && q.q.net_luid == id->net_luid && q.q.device_id == id->device_id;
    s->os.qok = s->valid;
    if (s->valid) {
        s->q = q.q;
        s->os.mbps = q.q.link_speed_mbps;
        s->os.epoch = q.q.context_epoch;
        s->os.generation = q.q.generation;
        s->regs_same = m5_others_equal(&q.q.regs, &qg->q.regs) && q.q.regs.endqt[3] == qg->q.regs.endqt[3] && q.q.hw_mode == qg->q.hw_mode;
    }
}

/** Every sample, as runs of the same OS state and the same answer, with times after the write and PHC relative to BaseT */
static void m7_print(unsigned from, unsigned to, double tw, long long base)
{
    unsigned i, j;

    for (i = from; i < to; i = j) {
        const M7_SAMPLE *a = &g_m7[i];
        for (j = i + 1; j < to; j++) {
            const M7_SAMPLE *b = &g_m7[j];
            if (b->os.s1 != a->os.s1 || b->os.s2 != a->os.s2 || b->valid != a->valid || b->regs_same != a->regs_same ||
                (a->valid && (b->q.current_status != a->q.current_status || b->q.current_reasons != a->q.current_reasons ||
                              b->q.next_status != a->q.next_status || b->q.next_reasons != a->q.next_reasons ||
                              b->q.snapshot_reasons != a->q.snapshot_reasons || b->q.current_commit.state != a->q.current_commit.state))) {
                break;
            }
        }
        printf("    [EVIDENCE] META-007 %+.1f .. %+.1f ms (%u): OS %d/%d tx=%llu | ", a->os.t0 - tw, g_m7[j - 1].os.t3 - tw, j - i, a->os.s1, a->os.s2,
               a->os.tx1);
        if (a->valid) {
            printf("current %u/0x%X next %u/0x%X snapshot 0x%X commit %u (%s), link %u, registers %s, PHC %+.1f ms to BaseT\n", a->q.current_status,
                   a->q.current_reasons, a->q.next_status, a->q.next_reasons, a->q.snapshot_reasons, a->q.current_commit.state, tas_ev_class(&a->q),
                   a->q.link_speed_mbps, a->regs_same ? "as committed" : "CHANGED", ((double)(long long)a->q.phc_after_ns - (double)base) / 1e6);
        } else {
            printf("no complete reply (ntstatus=0x%08lX information=%lu)\n", (unsigned long)a->os.qstatus, a->os.qgot);
        }
    }
    fflush(stdout);
}

static void run_meta_link(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame)
{
    AVB_TAS_OP_REQUEST op, sent;
    AVB_TAS_STATE s0, s;
    AVB_DRIVER_STATISTICS st0, st1;
    QUERY_READ q0, qg, qb;
    MIB_IF_ROW2 pre, fin;
    DWORD pre_err, fin_err, information = 0, t0;
    LP_PHY before, after;
    EV_TRACK track;
    TAS_EV_COUNT cb, cp;
    LP_COMPARE cmp = LP_UNTRUSTED;
    HANDLE hw = INVALID_HANDLE_VALUE;
    avb_u16 bmcr = 0, value;
    long long phc = 0, phc_write = 0, phc_now = 0, base, last_phc = 0;
    double tw = 0, t_change = 0, t_down = 0;
    unsigned n = 0, iw, i, i_past, n_past = 0, after_up = 0, past_base_in_up = 0, changed = 0, cls[4] = {0, 0, 0, 0};
    LONG st;
    BOOL committed, armed, control, guard, write_ok = FALSE, stats0 = FALSE, stats1, one_context, no_reset, attributed, link_event, stable, full;
    BOOL snap_ok = FALSE, link_ok;
    int last_os = -1;
    unsigned long long last_tx = 0, pre_mbps = 0, e;
    const char *missing = NULL;
    char why[900], phy_why[300];
    TAS_EV_OUT out;

    ZeroMemory(&before, sizeof(before));
    ZeroMemory(&after, sizeof(after));
    ZeroMemory(&s, sizeof(s));
    ZeroMemory(&st0, sizeof(st0));
    ZeroMemory(&st1, sizeof(st1));
    ZeroMemory(&cb, sizeof(cb));
    ZeroMemory(&cp, sizeof(cp));
    phy_why[0] = '\0';
    printf("\n  --- META-007: a link change without a detach under a retained schedule ---\n");
    query(h, &q0);
    if (!read_state(h, &s0) || s0.armed != AVB_TAS_STATE_CLEAN || !query_clean(&q0) || q0.q.net_luid != id->net_luid || q0.q.generation == 0 ||
        q0.q.context_epoch == 0 || !read_phc(h, &phc)) {
        verdict("BLOCKED", "COMMIT", index, id->device_id, "no clean pre-state with a reported pair on the bound adapter, or no PHC: nothing is committed");
        verdict("BLOCKED", "GUARD", index, id->device_id, "nothing was committed (see COMMIT): nothing is written");
        m5_not_run("BLOCKED", index, id->device_id, "nothing was committed (see COMMIT): nothing was written");
        return;
    }
    base = (phc + M7_LEAD_NS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS;
    build_op(&op, id->net_luid, &q0.q, base, frame);
    op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
    sent = op;
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE, &op, sizeof(op), &op, sizeof(op), &information);
    committed = st == 0 && information == (DWORD)sizeof(op) && op.client_op_id == sent.client_op_id && op.net_luid == sent.net_luid &&
                op.context_epoch == sent.context_epoch && op.expected_generation == sent.expected_generation &&
                memcmp(&op.schedule, &sent.schedule, sizeof(op.schedule)) == 0;
    op = sent;
    armed = read_state(h, &s) && state_matches(&s, base);
    query(h, &qg);
    control = committed && m5_mine(&qg, &op, id) && m5_record(&qg, &qg, &op) && qg.q.hw_mode == AVB_TAS_HWMODE_TSN;

    /* The guard: everything measured before the one write, the first missing condition is the reason */
    pre_err = m7_if(id->net_luid, &pre);
    if (!committed) {
        missing = "this case's commit (one complete STATUS_SUCCESS reply)";
    } else if (!armed) {
        missing = "the driver record ARMED with the committed gate list";
    } else if (!control || tas_ev_control(TRUE, &qg.q) != TAS_EV_PASS) {
        missing = "the positive control: this commit's pair, PENDING without reasons, next NONE, snapshot 0, RETAINED, TSN mode, before BaseT";
    } else if ((id->capabilities & INTEL_CAP_MDIO) == 0) {
        missing = "INTEL_CAP_MDIO: no owned link-change mechanism";
    } else if (pre_err != NO_ERROR || pre.MediaConnectState != MediaConnectStateConnected || pre.TransmitLinkSpeed == 0 ||
               pre.TransmitLinkSpeed == ~0ULL || pre.TransmitLinkSpeed % EV_BPS_PER_MBIT != 0) {
        missing = "an OS-connected link with a known whole-Mbit/s rate";
    } else {
        pre_mbps = pre.TransmitLinkSpeed / EV_BPS_PER_MBIT;
        hw = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);
        if (hw != INVALID_HANDLE_VALUE) {
            query(hw, &qb);
        }
        if (hw == INVALID_HANDLE_VALUE || !query_valid(&qb) || qb.q.net_luid != id->net_luid) {
            missing = "a read/write handle proven to be bound to this NET_LUID (an unbound MDIO request would reach another adapter)";
        } else if (!lp_phy_snap(hw, "before", TRUE, &before, phy_why, sizeof(phy_why)) || !lp_phy_allows_restart(&before, phy_why, sizeof(phy_why))) {
            missing = phy_why;
        } else {
            stats0 = read_stats(h, &st0);
            if (!stats0) {
                missing = "the driver statistics before the event";
            }
        }
    }
    if (missing == NULL) {   /* the state before the write, sampled the same way, and once more immediately before it */
        double ts = m7_ms();
        while (m7_ms() - ts < M7_BASELINE_MS && n < M7_MAX_SAMPLES) {
            m7_sample(h, id, &qg, &g_m7[n++]);
            Sleep(M7_PERIOD_MS);
        }
        if (!lp_mdio(hw, FALSE, LP_REG_BMCR, &bmcr, "before the write") || bmcr != before.bmcr) {
            missing = "BMCR read again equal to the guard's value";
        } else {
            m7_sample(h, id, &qg, &g_m7[n++]);
            for (i = 0; i < n && missing == NULL; i++) {
                if (!g_m7[i].valid || !ev_expected(&g_m7[i].os, &e) || e != pre_mbps || tas_ev_control(TRUE, &g_m7[i].q) != TAS_EV_PASS) {
                    missing = "the link and the PENDING answer stable in every sample before the write, the last one immediately before it";
                }
            }
        }
        if (missing == NULL && (!read_phc(h, &phc_write) || phc_write >= base || base - phc_write < M7_MARGIN_NS)) {
            missing = "the PHC at least 35 s before BaseT immediately before the write";
        }
    }
    guard = missing == NULL;

    sprintf_s(why, sizeof(why), "ACTIVATE op=0x%016llX base=%lld (PHC %lld) ntstatus=0x%08lX information=%lu, pair epoch %llu generation %llu -> %llu, record %d",
              op.client_op_id, base, phc, (unsigned long)st, information, op.context_epoch, op.expected_generation, qg.q.generation, (int)s.armed);
    verdict(committed ? "PASS" : "FAIL", "COMMIT", index, id->device_id, why);
    print_status("guard (positive control)", &qg);
    sprintf_s(why, sizeof(why), "missing: %s", guard ? "" : missing);
    if (guard) {
        sprintf_s(why, sizeof(why), "every precondition measured: PHY 0x%04X 0x%04X at address %u, BMCR 0x%04X, BMSR 0x%04X, OS connected at %llu Mbit/s, "
                  "PHC %.3f s before BaseT", before.id1, before.id2, LP_PHY_ADDR, before.bmcr, before.bmsr, pre_mbps, (double)(base - phc_write) / 1e9);
    }
    verdict(guard ? "PASS" : "INCONCLUSIVE", "GUARD", index, id->device_id, why);
    out = committed && m5_mine(&qg, &op, id) ? tas_ev_control(TRUE, &qg.q) : TAS_EV_INCONCLUSIVE;
    sprintf_s(why, sizeof(why), "required PENDING 3/0x0, next 1/0x0, snapshot 0, commit RETAINED 2; observed %u/0x%X next %u/0x%X snapshot 0x%X commit %u",
              qg.q.current_status, qg.q.current_reasons, qg.q.next_status, qg.q.next_reasons, qg.q.snapshot_reasons, qg.q.current_commit.state);
    verdict(out == TAS_EV_PASS ? "PASS" : (out == TAS_EV_FAIL ? "FAIL" : "INCONCLUSIVE"), "CONTROL_BEFORE", index, id->device_id, why);
    if (!guard) {
        for (i = 1; i < sizeof(m7_lines) / sizeof(m7_lines[0]); i++) {
            verdict("INCONCLUSIVE", m7_lines[i], index, id->device_id, "the guard did not hold (see GUARD): nothing was written");
        }
        if (n != 0) {
            m7_print(0, n, m7_ms(), base);
        }
        if (hw != INVALID_HANDLE_VALUE) {
            CloseHandle(hw);
        }
        return;
    }

    /* The one write: the value read plus the restart command, nothing else */
    iw = n;
    value = (avb_u16)(before.bmcr | LP_BMCR_ANRESTART);
    g_m7_did = id->device_id;
    InterlockedExchange(&g_m7_adapter, (LONG)index);
    tw = m7_ms();
    write_ok = lp_mdio(hw, TRUE, LP_REG_BMCR, &value, "restart auto-negotiation (META-007)");
    t_change = tw;
    ev_track_start(&track, &g_m7[iw - 1].os);
    while (n < M7_MAX_SAMPLES) {
        M7_SAMPLE *p = &g_m7[n++];
        BOOL had_down = track.saw_down;
        int os;
        double now;

        m7_sample(h, id, &qg, p);
        ev_track(&track, &p->os);
        os = ev_os(&p->os);
        now = p->os.t3;
        if (os != last_os || (os == 2 && p->os.tx1 != last_tx)) {
            t_change = now;
            last_os = os;
            last_tx = p->os.tx1;
        }
        if (track.saw_down && !had_down) {
            t_down = now;
        }
        if ((!track.saw_down && now - tw > M7_DOWN_BOUND_MS) || (track.phase == EV_PHASE_DOWN && now - t_down > M7_UP_BOUND_MS) ||
            (track.phase == EV_PHASE_UP && now - t_change >= M7_STABLE_MS) || now - tw > M7_DOWN_BOUND_MS + M7_UP_BOUND_MS + M7_STABLE_MS) {
            break;
        }
        Sleep(M7_PERIOD_MS);
    }
    full = n == M7_MAX_SAMPLES;
    stable = last_os == 2 && g_m7[n - 1].os.t3 - t_change >= M7_STABLE_MS;

    /* Past BaseT: the PHC one cycle beyond it, then two samples */
    t0 = GetTickCount();
    while (GetTickCount() - t0 < M7_PAST_BOUND_MS && (!read_phc(h, &phc_now) || phc_now < base + CYCLE_NS)) {
        Sleep(200);
    }
    i_past = n;
    if (phc_now >= base + CYCLE_NS) {
        m7_sample(h, id, &qg, &g_m7[n++]);
        m7_sample(h, id, &qg, &g_m7[n++]);
        n_past = 2;
    }
    stats1 = read_stats(h, &st1);
    m7_print(0, n, tw, base);

    /* Attribution: the transition seen by the OS after the write, one context throughout, no PHC reset */
    link_event = write_ok && track.saw_down && track.saw_up;
    one_context = stats0 && stats1 && st0.FilterAttachCount == st1.FilterAttachCount && st0.FilterDetachCount == st1.FilterDetachCount &&
                  st0.FilterPauseCount == st1.FilterPauseCount && st0.FilterRestartCount == st1.FilterRestartCount;
    no_reset = TRUE;
    for (i = 0; i < n; i++) {
        const M7_SAMPLE *p = &g_m7[i];
        if (!p->valid) {
            continue;
        }
        one_context = one_context && p->q.context_epoch == op.context_epoch && p->q.generation == op.expected_generation + 1;
        no_reset = no_reset && p->q.current_commit.state != AVB_TAS_COMMIT_PHC_DISCONTINUOUS && (long long)p->q.phc_before_ns >= last_phc &&
                   p->q.phc_after_ns >= p->q.phc_before_ns;
        last_phc = (long long)p->q.phc_before_ns;
        changed += i >= iw && !p->regs_same;
    }
    attributed = link_event && one_context && no_reset && !full;
    sprintf_s(why, sizeof(why), "write %s; after it the OS reported the link %s%s; %u samples%s", write_ok ? "accepted" : "NOT accepted (it may still have reached "
              "the PHY)", track.saw_down ? "disconnected" : "never disconnected", track.saw_down ? (track.saw_up ? " and connected again" : " and not "
              "connected again") : "", n - iw, full ? " (sample capacity reached)" : "");
    verdict(link_event ? "PASS" : "INCONCLUSIVE", "LINK_EVENT", index, id->device_id, why);
    sprintf_s(why, sizeof(why), "epoch %llu and generation %llu in every reply: %s; attach %llu/%llu detach %llu/%llu pause %llu/%llu restart %llu/%llu; PHC "
              "monotonic and commit never PHC_DISCONTINUOUS: %s", op.context_epoch, op.expected_generation + 1, one_context ? "yes" : "NO",
              st0.FilterAttachCount, st1.FilterAttachCount, st0.FilterDetachCount, st1.FilterDetachCount, st0.FilterPauseCount, st1.FilterPauseCount,
              st0.FilterRestartCount, st1.FilterRestartCount, no_reset ? "yes" : "NO");
    verdict(one_context && no_reset ? "PASS" : "INCONCLUSIVE", "CONTEXT", index, id->device_id, one_context && no_reset ? why :
            "not attributable to the link change alone; no verdict on the status");
    if (!(one_context && no_reset)) {
        printf("    [EVIDENCE] META-007 CONTEXT: %s\n", why);
    }
    printf("    [EVIDENCE] META-007 schedule registers after the write: %u sample(s) differ from the committed ones (reported, not judged; EG-12)\n", changed);

    /* Before BaseT: every reply after the link is back; the transition itself is evidence only */
    ev_track_start(&track, &g_m7[iw - 1].os);
    for (i = iw; i < i_past; i++) {
        const M7_SAMPLE *p = &g_m7[i];
        ev_track(&track, &p->os);
        if (track.phase != EV_PHASE_UP) {
            if (!p->valid) { cls[3]++; } else if (strcmp(tas_ev_class(&p->q), "PENDING") == 0) { cls[0]++; }
            else if (strcmp(tas_ev_class(&p->q), "EVENT_UNRECONCILED") == 0) { cls[1]++; } else { cls[2]++; }
            continue;
        }
        if (p->valid && (long long)p->q.phc_after_ns >= base) {
            past_base_in_up++;
            continue;
        }
        after_up++;
        tas_ev_count(&cb, tas_ev_unreconciled(p->valid, &p->q));
    }
    printf("    [EVIDENCE] META-007 during the transition (evidence only, the order of NDIS indication and OS table is unknown): PENDING %u, "
           "EVENT_UNRECONCILED %u, other %u, no complete reply %u\n", cls[0], cls[1], cls[2], cls[3]);
    out = tas_ev_phase(&cb, attributed);
    sprintf_s(why, sizeof(why), "after the link was back, before BaseT: %u replies, %u as required (S1 UNKNOWN, EVENT_UNRECONCILED, slot reasons 0), %u not, %u "
              "incomplete%s; %u replies were already past BaseT%s", after_up, cb.pass, cb.fail, cb.missing, after_up == 0 ? " (none: not measured)" : "",
              past_base_in_up, attributed ? "" : "; the event is not attributed (LINK_EVENT, CONTEXT)");
    verdict(out == TAS_EV_PASS ? "PASS" : (out == TAS_EV_FAIL ? "FAIL" : "INCONCLUSIVE"), "BEFORE_BASET", index, id->device_id, why);
    for (i = i_past; i < i_past + n_past; i++) {
        tas_ev_count(&cp, tas_ev_unreconciled(g_m7[i].valid && (long long)g_m7[i].q.phc_before_ns > base, &g_m7[i].q));
    }
    out = tas_ev_phase(&cp, attributed);
    sprintf_s(why, sizeof(why), "past BaseT: %u replies, %u as required, %u not (observed %u/0x%X next %u/0x%X snapshot 0x%X), %u incomplete%s", n_past, cp.pass, cp.fail,
              n_past ? g_m7[i_past].q.current_status : 0u, n_past ? g_m7[i_past].q.current_reasons : 0u, n_past ? g_m7[i_past].q.next_status : 0u,
              n_past ? g_m7[i_past].q.next_reasons : 0u, n_past ? g_m7[i_past].q.snapshot_reasons : 0u, cp.missing,
              n_past == 0 ? "; the PHC did not pass BaseT within the bound: not measured" : "");
    verdict(out == TAS_EV_PASS ? "PASS" : (out == TAS_EV_FAIL ? "FAIL" : "INCONCLUSIVE"), "PAST_BASET", index, id->device_id, why);

    /* LINK_RESTORE: the link as before and stable, the PHY by #472's rules. The owned NIC-cycle cleanup follows in every case */
    fin_err = m7_if(id->net_luid, &fin);
    snap_ok = lp_phy_snap(hw, "after", FALSE, &after, phy_why, sizeof(phy_why));
    if (snap_ok) {
        cmp = lp_compare_phy(&before, &after, phy_why, sizeof(phy_why));
    }
    link_ok = fin_err == NO_ERROR && fin.MediaConnectState == pre.MediaConnectState && fin.TransmitLinkSpeed == pre.TransmitLinkSpeed &&
              fin.ReceiveLinkSpeed == pre.ReceiveLinkSpeed;
    sprintf_s(why, sizeof(why), "OS before %d tx=%llu rx=%llu, after err=%lu %d tx=%llu rx=%llu, %s; PHY: %s%s", (int)pre.MediaConnectState, pre.TransmitLinkSpeed,
              pre.ReceiveLinkSpeed, fin_err, (int)fin.MediaConnectState, fin.TransmitLinkSpeed, fin.ReceiveLinkSpeed, stable ? "stable" : "NOT stable",
              !snap_ok ? "not read: " : (cmp == LP_SAME ? "identity and compared configuration as before" : (cmp == LP_VIOLATION ? "" : "")), phy_why);
    verdict(fin_err == NO_ERROR && (!link_ok || !stable || (snap_ok && cmp == LP_VIOLATION)) ? "CLEANUP_FAILED" :
            (fin_err != NO_ERROR || !snap_ok || cmp == LP_UNTRUSTED ? "INCONCLUSIVE_RESTORATION" : "PASS"), "LINK_RESTORE", index, id->device_id, why);
    InterlockedExchange(&g_m7_adapter, -1);
    CloseHandle(hw);
}
#endif

/** h: the bound handle of every access of this case. The caller owns the NIC-cycle cleanup. No print between the commit and the last query:
 *  the PHC phase of every step is measured, and the fewer delays the better */
static void run_meta_mismatch(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u32 frame)
{
#ifdef NDEBUG
    (void)h; (void)frame;
    verdict("INCONCLUSIVE", "COMMIT", index, id->device_id, "Release build: READ_REGISTER and WRITE_REGISTER are Debug-only, nothing is committed or written");
    verdict("INCONCLUSIVE", "GUARD", index, id->device_id, "Release build: nothing is written");
    m5_not_run("INCONCLUSIVE", index, id->device_id, "Release build: not executable here (never PASS)");
#else
    static const avb_u32 offset[M5_REGS] = { I226_STQT0, I226_STQT1, I226_STQT2, I226_STQT3, I226_ENDQT0, I226_ENDQT1, I226_ENDQT2, I226_ENDQT3,
                                             I226_QBVCYCLET };
    IOCTL_VERSION ver = {0};
    AVB_TAS_OP_REQUEST op, sent;
    AVB_TAS_STATE s0, s;
    QUERY_READ q0, qg, qr, qj, qc;
    avb_u32 reg[M5_REGS], want[M5_REGS], deviated = 0, back = 0;
    LONG reg_st[M5_REGS], wst, bst, st, restored = OWNED_MUT_NONE;
    volatile BOOL issued = FALSE;
    M5_RUN *run;
    TAS_STATUS_CONTROL c;
    TAS_STATUS_CLASS cls;
    DWORD br = 0, information = 0;
    long long phc = 0, phc_write = 0, base;
    BOOL committed, armed, nine = TRUE, owned, phase, guard, deviation, r2, r1, control;
    const char *missing;
    char why[800];
    unsigned k;

    if (!DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &ver, sizeof(ver), &ver, sizeof(ver), &br, NULL) || br < sizeof(ver) ||
        !(ver.Flags & AVB_VERSION_FLAG_DEBUG_BUILD)) {
        verdict("INCONCLUSIVE", "COMMIT", index, id->device_id, "no Debug driver shown (GET_VERSION): nothing is committed or written");
        verdict("INCONCLUSIVE", "GUARD", index, id->device_id, "no Debug driver shown (GET_VERSION): nothing is written");
        m5_not_run("INCONCLUSIVE", index, id->device_id, "no Debug driver shown: not exercised (never PASS)");
        return;
    }
    ZeroMemory(&qc, sizeof(qc));
    ZeroMemory(&s, sizeof(s));
    ZeroMemory(&g_m5_qr, sizeof(g_m5_qr));
    ZeroMemory(&g_m5_qj, sizeof(g_m5_qj));
    run = m5_new(id->net_luid);
    if (run == NULL) {
        verdict("BLOCKED", "COMMIT", index, id->device_id, "no record or events that order the write against an abort: nothing is committed");
        verdict("BLOCKED", "GUARD", index, id->device_id, "nothing was committed (see COMMIT): nothing is written");
        m5_not_run("BLOCKED", index, id->device_id, "nothing was committed (see COMMIT): nothing was written");
        return;
    }
    query(h, &q0);
    if (!read_state(h, &s0) || s0.armed != AVB_TAS_STATE_CLEAN || !query_clean(&q0) || q0.q.net_luid != id->net_luid || q0.q.generation == 0 ||
        q0.q.context_epoch == 0 || !read_phc(h, &phc)) {
        verdict("BLOCKED", "COMMIT", index, id->device_id, "no clean pre-state with a reported pair on the bound adapter, or no PHC: nothing is committed");
        verdict("BLOCKED", "GUARD", index, id->device_id, "nothing was committed (see COMMIT): nothing is written");
        m5_not_run("BLOCKED", index, id->device_id, "nothing was committed (see COMMIT): nothing was written");
        return;
    }
    base = (phc + M5_LEAD_NS + CYCLE_NS - 1) / CYCLE_NS * CYCLE_NS;
    build_op(&op, id->net_luid, &q0.q, base, frame);
    op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
    sent = op;
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE, &op, sizeof(op), &op, sizeof(op), &information);
    committed = st == 0 && information == (DWORD)sizeof(op) && op.client_op_id == sent.client_op_id && op.net_luid == sent.net_luid &&
                op.context_epoch == sent.context_epoch && op.expected_generation == sent.expected_generation &&
                memcmp(&op.schedule, &sent.schedule, sizeof(op.schedule)) == 0;
    op = sent;

    /* The guard: its own query, apart from the oracle's reference. Reads only */
    armed = read_state(h, &s) && state_matches(&s, base);
    query(h, &qg);
    for (k = 0; k < AVB_TAS_QUEUES; k++) {
        want[k] = qg.q.regs.stqt[k];
        want[4 + k] = qg.q.regs.endqt[k];
    }
    want[8] = qg.q.regs.qbvcyclet;
    for (k = 0; k < M5_REGS; k++) {
        reg[k] = 0;
        reg_st[k] = committed ? m5_access(h, IOCTL_AVB_READ_REGISTER, offset[k], &reg[k]) : (LONG)AVB_NTSTATUS_UNAVAILABLE;
        nine = nine && reg_st[k] == 0 && reg[k] == want[k];
    }
    deviated = (avb_u32)I226_ENDQT_SET(reg[7], I226_ENDQT_END_TIME_MASK, I226_ENDQT_END_TIME_SHIFT, M5_END_NS);
    owned = owned_mutation_own(&run->m, h);   /* a duplicate: the same file object, the same binding */
    run->own = run->m.handle;
    phase = read_phc(h, &phc_write) && phc_write < base && base - phc_write >= M5_MARGIN_NS;
    missing = !committed ? "this case's commit (one complete STATUS_SUCCESS reply)" :
              (!armed ? "the driver record ARMED with the committed gate list" :
              (!m5_mine(&qg, &op, id) ? "an observable reply of this adapter at this commit's epoch and generation, before BaseT" :
              (qg.q.hw_mode != AVB_TAS_HWMODE_TSN || !m5_r1(&qg) || !m5_record(&qg, &qg, &op) ? "the initial state: TSN mode, PENDING, next NONE, RETAINED "
               "with the committed schedule" :
              (!nine ? "nine registers read through the bound handle equal to the query's own values" :
              (I226_ENDQT_GET(reg[7], I226_ENDQT_END_TIME_MASK, I226_ENDQT_END_TIME_SHIFT) != op.schedule.queue[3].end_ns ||
               deviated == reg[7] ? "ENDQT3.END_TIME as committed and different from the deviation" :
              (!owned ? "a handle of the change's own, duplicated from the bound one" :
              (!phase ? "the PHC read at least 1.5 s before BaseT immediately before the write" : NULL)))))));
    guard = missing == NULL;
    if (!guard) {
        owned_mutation_leave(&run->m);   /* not run: its handle is closed here */
    } else {
        run->offset = offset[7];
        run->raw = reg[7];
        run->deviated = deviated;
        run->m.write = m5_write;
        run->m.observe = g_meta_case == 6 ? m6_observe : m5_observe;
        run->m.restore = m5_restore;
        restored = owned_mutation_run(&run->m, M5_ABORT_MS, &issued);   /* owed from before the write is sent; restored on every way out */
        if (issued) {
            query(h, &qc);   /* after the restoration */
        }
    }
    wst = run->wst;
    bst = run->bst;
    back = run->back;
    qr = g_m5_qr;
    qj = g_m5_qj;

    /* Everything below only prints and judges */
    printf("    [EVIDENCE] EXCEPTION (Q 2026-11-25, %s): READ_REGISTER x9, WRITE_REGISTER x2 at the generated ENDQT3 offset; Debug driver flags=0x%04X\n",
           g_meta_case == 6 ? "the one further run META-006 only" : "this case only", ver.Flags);
    print_status("before the commit", &q0);
    sprintf_s(why, sizeof(why), "ACTIVATE op=0x%016llX base=%lld (PHC %lld) ntstatus=0x%08lX information=%lu, pair epoch %llu generation %llu -> %llu, record %d",
              op.client_op_id, base, phc, (unsigned long)st, information, op.context_epoch, op.expected_generation, qg.q.generation, (int)s.armed);
    verdict(committed ? "PASS" : "FAIL", "COMMIT", index, id->device_id, why);
    print_status("guard", &qg);
    for (k = 0; k < M5_REGS; k++) {
        printf("    [EVIDENCE] guard %s%u offset 0x%05X: READ_REGISTER 0x%08lX value 0x%08X, query 0x%08X\n", k < 4 ? "STQT" : (k < 8 ? "ENDQT" : "QBVCYCLET"),
               k < 4 ? k : (k < 8 ? k - 4 : 0), offset[k], (unsigned long)reg_st[k], reg[k], want[k]);
    }
    printf("    [EVIDENCE] PHC immediately before the write %lld, BaseT %lld\n", phc_write, base);
    sprintf_s(why, sizeof(why), "%s%s", guard ? "every precondition measured on the bound handle" : "missing: ", guard ? "" : missing);
    verdict(guard ? "PASS" : "INCONCLUSIVE", "GUARD", index, id->device_id, why);
    if (!guard) {
        m5_not_run("INCONCLUSIVE", index, id->device_id, "the guard did not hold (see GUARD): nothing was written");
        return;
    }
    if (!issued) {
        m5_not_run("INCONCLUSIVE", index, id->device_id, "aborted before the deviation was sent: nothing was written");
        return;
    }
    print_status("reference under the deviation", &qr);
    print_status("judged under the deviation", &qj);
    print_status("after the restoration", &qc);
    sprintf_s(why, sizeof(why), "ENDQT3 offset 0x%05X raw before 0x%08X, deviation 0x%08X: write 0x%08lX; restoration write 0x%08lX, read 0x%08lX value 0x%08X%s",
              run->offset, run->raw, deviated, (unsigned long)wst, (unsigned long)run->write_st, (unsigned long)run->read_st, run->value,
              restored == M5_RESTORE_VERIFIED ? ": the exact raw value" : (restored == M5_RESTORE_DIFFERS ? ": another value" :
              (restored == M5_RESTORE_UNREAD ? ": not read" : ": its end was not seen")));
    verdict(m5_restore_tag(restored), "REG_RESTORE", index, id->device_id, why);
    sprintf_s(why, sizeof(why), "the change's own handle %p (the case's %p), duplicated from the bound one before the write; closed %ld times, now %p (required: "
              "closed once, after the writer left and the restoration ended)", run->own, h, run->m.closed, run->m.handle);
    verdict(owned_mutation_open(&run->m) || restored == OWNED_MUT_UNCONFIRMED ? "INCONCLUSIVE_RESTORATION" : (run->own != NULL && run->own != h && run->m.closed == 1 && run->m.handle == NULL ?
            "PASS" : "FAIL"), "HANDLE", index, id->device_id, why);

    deviation = bst == 0 && back == deviated && m5_mine(&qr, &op, id) && m5_mine(&qj, &op, id) && qr.q.regs.endqt[3] == deviated &&
                qj.q.regs.endqt[3] == deviated && m5_others_equal(&qr.q.regs, &qg.q.regs) && m5_others_equal(&qj.q.regs, &qg.q.regs);
    sprintf_s(why, sizeof(why), "read back 0x%08lX value 0x%08X; ENDQT3 in the reference 0x%08X and in the judged query 0x%08X (required 0x%08X before both), other "
              "compared registers %s, this commit's pair before BaseT: reference %d, judged %d", (unsigned long)bst, back, qr.q.regs.endqt[3],
              qj.q.regs.endqt[3], deviated, m5_others_equal(&qr.q.regs, &qg.q.regs) && m5_others_equal(&qj.q.regs, &qg.q.regs) ? "unchanged" : "CHANGED",
              m5_mine(&qr, &op, id), m5_mine(&qj, &op, id));
    verdict(deviation ? "PASS" : "INCONCLUSIVE", "DEVIATION", index, id->device_id, why);
    if (g_meta_case == 6) {
        m6_judge(h, index, id, run, deviation, restored, &op, &qg, &qj, &qc);
        return;
    }
    meta_line("GENERATION", index, id->device_id, &qg, &qj, 0, "two queries and a raw register write under the committed schedule");

    /* R2: the driver's own answer to the real deviation, in both queries */
    r2 = deviation && m5_r2(&qr) && m5_r2(&qj) && m5_record(&qr, &qg, &op) && m5_record(&qj, &qg, &op);
    sprintf_s(why, sizeof(why), "required 6/0x8, next 7/0x1000, commit 4 with the committed schedule and bracket; reference %u/0x%X next %u/0x%X commit %u, judged "
              "%u/0x%X next %u/0x%X commit %u, record and bracket kept %d/%d%s", qr.q.current_status, qr.q.current_reasons, qr.q.next_status,
              qr.q.next_reasons, qr.q.current_commit.state, qj.q.current_status, qj.q.current_reasons, qj.q.next_status, qj.q.next_reasons,
              qj.q.current_commit.state, m5_record(&qr, &qg, &op), m5_record(&qj, &qg, &op), deviation ? "" : "; the deviation is not established (see DEVIATION)");
    verdict(!deviation ? "INCONCLUSIVE" : (r2 ? "PASS" : "FAIL"), "R2", index, id->device_id, why);

    /* The --hold oracle on these real replies: a correct R2 answer is no positive control and no failure */
    tas_status_control(query_valid(&qr), &qr.q, query_valid(&qj), &qj.q, &op, FALSE, TAS_STATUS_K8_VERIFIED, &c);
    for (k = 0; k < 2; k++) {
        cls = k == 0 ? tas_status_slot(AVB_TAS_ST_PENDING, query_valid(&qj), &qj.q, &c) : tas_status_next(query_valid(&qj), &qj.q, &c);
        sprintf_s(why, sizeof(why), "oracle class %d (%s: %s), contradiction 0x%X; required: not judged, a measured contradiction (a correct R2 answer is no positive "
                  "control and no failure)%s", (int)cls, tas_status_tag(cls), tas_status_class_name(cls), c.contradiction, r2 ? "" : "; R2 is not established");
        verdict(!r2 ? "INCONCLUSIVE" : (cls == TAS_STATUS_CONTROL_LOST ? "PASS" : "FAIL"), k == 0 ? "ORACLE_SLOT" : "ORACLE_NEXT", index, id->device_id, why);
    }

    /* After the restoration: the driver's answer, then the oracle with the deviated reference */
    control = restored == M5_RESTORE_VERIFIED && m5_mine(&qc, &op, id) && qc.q.regs.endqt[3] == qg.q.regs.endqt[3] && m5_others_equal(&qc.q.regs, &qg.q.regs);
    r1 = control && m5_r1(&qc) && m5_record(&qc, &qg, &op);
    sprintf_s(why, sizeof(why), "required 3/0x0, next 1/0x0, commit 2 with the committed schedule and bracket; observed %u/0x%X next %u/0x%X commit %u, ENDQT3 0x%08X%s",
              qc.q.current_status, qc.q.current_reasons, qc.q.next_status, qc.q.next_reasons, qc.q.current_commit.state, qc.q.regs.endqt[3],
              control ? "" : "; the restored state before BaseT is not established");
    verdict(!control ? "INCONCLUSIVE" : (r1 ? "PASS" : "FAIL"), "CONTROL", index, id->device_id, why);
    meta_line("GENERATION_RESTORED", index, id->device_id, &qj, &qc, 0, "the restoration of the register");
    tas_status_control(query_valid(&qr), &qr.q, query_valid(&qc), &qc.q, &op, FALSE, TAS_STATUS_K8_VERIFIED, &c);
    for (k = 0; k < 2; k++) {
        cls = k == 0 ? tas_status_slot(AVB_TAS_ST_PENDING, query_valid(&qc), &qc.q, &c) : tas_status_next(query_valid(&qc), &qc.q, &c);
        sprintf_s(why, sizeof(why), "oracle class %d (%s: %s), contradiction 0x%X, reference with the deviation; required: PASS, the current registers equal the committed "
                  "schedule%s", (int)cls, tas_status_tag(cls), tas_status_class_name(cls), c.contradiction, r1 && r2 ? "" : "; R2 or CONTROL is not established");
        verdict(!(r1 && r2) ? "INCONCLUSIVE" : (cls == TAS_STATUS_PASS ? "PASS" : "FAIL"), k == 0 ? "ORACLE_RESTORED_SLOT" : "ORACLE_RESTORED_NEXT", index,
                id->device_id, why);
    }
#endif
}

/* Every case starts from its own state: nothing a previous case counted, captured or left pending is carried over. g_op_id alone
 * continues - client_op_id stays distinct within the process */
/** The lookup fields of one reply, raw (#379) */
static void print_lookup(const char *label, const QUERY_READ *r)
{
    const AVB_TAS_OP_RECORD *k = &r->q.lookup;

    printf("    [EVIDENCE] lookup %s: ntstatus=0x%08lX information=%lu net_luid=0x%016llX lookup_client_op_id=0x%016llX lookup_result=%u | "
           "record client_op_id=0x%016llX net_luid=0x%016llX epoch=%llu generation_after=%llu result=%u ntstatus=0x%08X stage=%u "
           "operation=%u hw_effect=%u op_flags=0x%X bracket=[%llu, %llu]\n", label, (unsigned long)r->status, r->got, r->q.net_luid,
           r->q.lookup_client_op_id, r->q.lookup_result, k->client_op_id, k->net_luid, k->context_epoch, k->generation_after, k->result,
           k->ntstatus, k->stage, k->operation, k->hw_effect, k->op_flags, k->phc_before_commit_ns, k->phc_after_commit_ns);
}

/** One lookup line (#379). executed: a write-attempted failed operation is established, so a recording obligation exists; without it
 *  every line is BLOCKED except an observed disclosure on another instance */
static void lk_verdict(const char *check, UINT32 index, avb_u16 did, TAS_LK_OUT o, const QUERY_READ *r, BOOL originating, BOOL executed,
                       const char *who)
{
    char reason[700];

    if (!executed && !(o == TAS_LK_FAIL && !originating && r->q.lookup_result == AVB_TAS_LOOKUP_FOUND)) {
        sprintf_s(reason, sizeof(reason), "%s: no write-attempted failed operation established (see OPERATION), so no record is owed; "
                  "lookup_result %u printed, not judged", who, r->q.lookup_result);
        verdict("BLOCKED", check, index, did, reason);
        return;
    }
    switch (o) {
    case TAS_LK_PASS:
        sprintf_s(reason, sizeof(reason), "%s: %s", who, originating ? "FOUND" : "NOT_FOUND");
        verdict("PASS", check, index, did, reason);
        break;
    case TAS_LK_NOT_IMPLEMENTED:
        sprintf_s(reason, sizeof(reason), "%s: %s (#365 12.1/12.2): nothing was searched, so %s is not shown; nonpassing", who,
                  r->status == (LONG)STATUS_NOT_IMPLEMENTED ? "the query is not implemented for this adapter (STATUS_NOT_IMPLEMENTED)"
                                                            : "lookup_result NOT_IMPLEMENTED, no #352 store",
                  originating ? "retrieval" : "isolation");
        verdict("SKIP_NOT_IMPLEMENTED", check, index, did, reason);
        break;
    case TAS_LK_UNSUPPORTED:
        printf("[SKIP_UNSUPPORTED] %s-%s/adapter:%u did=0x%04X: %s: STATUS_NOT_SUPPORTED, the adapter does not advertise INTEL_CAP_TSN_TAS: "
               "no lookup happened, so isolation is not exercised on this adapter (not NOT_FOUND)\n", g_case, check, index, did, who);
        break;
    case TAS_LK_INCONCLUSIVE:
        sprintf_s(reason, sizeof(reason), "%s: no answer to judge: query ntstatus=0x%08lX information=%lu, reply net_luid=0x%016llX "
                  "(a failed query, or the reply not naming the instance's adapter)", who, (unsigned long)r->status, r->got, r->q.net_luid);
        verdict("INCONCLUSIVE", check, index, did, reason);
        break;
    default:
        sprintf_s(reason, sizeof(reason), "%s: query ntstatus=0x%08lX information=%lu lookup_result=%u, record client_op_id=0x%016llX: "
                  "%s", who, (unsigned long)r->status, r->got, r->q.lookup_result, r->q.lookup.client_op_id,
                  originating ? "the originating open instance must get FOUND with a complete reply (#352 AC1)"
                              : "another open instance or adapter must get NOT_FOUND and no record bytes (#352 AC2, #365 12.2 U1)");
        verdict("FAIL", check, index, did, reason);
        break;
    }
}

/* The lookup lines of one --failure-retrieval case (#379), from the first query after the operation (qa, on the originating instance h):
 * ORIGIN, CONTENT, STAGE, DUPLICATE, INSTANCE, OTHER_ADAPTER. executed: the operation's record is owed (#352 decision 2026-11-26).
 * x: what that record must contain. Closes h2 and every handle it opens; h stays open for the caller's owned cleanup */
static void fr_judge_lookups(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, avb_u64 op_id,
                             const QUERY_READ *qa, BOOL executed, const TAS_LK_EXPECT *x)
{
    QUERY_READ qd, qi, qo;
    TAS_LK_CONTENT c;
    TAS_LK_OUT o_origin, o;
    HANDLE hd = NULL;
    unsigned others = 0;
    UINT32 k;
    BOOL found;
    char reason[1200];
    const AVB_TAS_OP_RECORD *rec = &qa->q.lookup;

    /* ORIGIN, CONTENT, STAGE */
    o_origin = tas_lk_reply(TRUE, qa->status, qa->got, &qa->q, id->net_luid, TRUE, TRUE);
    lk_verdict("ORIGIN", index, id->device_id, o_origin, qa, TRUE, executed, "originating open instance");
    found = executed && o_origin == TAS_LK_PASS;
    if (!found) {
        verdict("BLOCKED", "CONTENT", index, id->device_id, "no record retrieved on the originating open instance (see ORIGIN)");
        verdict("BLOCKED", "STAGE", index, id->device_id, "no record retrieved on the originating open instance (see ORIGIN)");
    } else {
        c = tas_lk_content(rec, x);
        sprintf_s(reason, sizeof(reason), "differing 0x%X, not established 0x%X (0x1 id, 0x2 luid, 0x4 epoch, 0x8 generation_after, 0x10 "
                  "result, 0x20 ntstatus); expected op 0x%016llX luid 0x%016llX epoch %llu generation_after %llu result %u ntstatus "
                  "0x%08lX (%s); record op 0x%016llX luid 0x%016llX epoch %llu generation_after %llu result %u ntstatus 0x%08X",
                  c.mismatch & TAS_LK_IDENTITY, c.unmeasured & TAS_LK_IDENTITY, x->client_op_id, x->net_luid, x->context_epoch,
                  x->generation_after, x->result, (unsigned long)x->ntstatus, x->outcome_known ? "outcome established" :
                  "outcome not established", rec->client_op_id, rec->net_luid, rec->context_epoch, rec->generation_after, rec->result,
                  rec->ntstatus);
        o = tas_lk_content_out(c, TAS_LK_IDENTITY);
        verdict(o == TAS_LK_PASS ? "PASS" : o == TAS_LK_FAIL ? "FAIL" : "INCONCLUSIVE", "CONTENT", index, id->device_id, reason);
        sprintf_s(reason, sizeof(reason), "differing 0x%X, not established 0x%X (0x40 operation, 0x80 stage, 0x100 hw_effect, 0x200 "
                  "op_flags, 0x400 bracket without its validity bit or reversed); expected operation %u stage %u hw_effect %u op_flags "
                  "0x%X (#352 decision 2026-11-26); record operation %u stage %u hw_effect %u op_flags 0x%X bracket [%llu, %llu]",
                  c.mismatch & TAS_LK_FIELDS, c.unmeasured & TAS_LK_FIELDS, x->operation, x->stage, x->hw_effect, x->op_flags,
                  rec->operation, rec->stage, rec->hw_effect, rec->op_flags, rec->phc_before_commit_ns, rec->phc_after_commit_ns);
        o = tas_lk_content_out(c, TAS_LK_FIELDS);
        verdict(o == TAS_LK_PASS ? "PASS" : o == TAS_LK_FAIL ? "FAIL" : "INCONCLUSIVE", "STAGE", index, id->device_id, reason);
    }

    /* DUPLICATE: the same file object through another handle value */
    if (!DuplicateHandle(GetCurrentProcess(), h, GetCurrentProcess(), &hd, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
        sprintf_s(reason, sizeof(reason), "DuplicateHandle failed (error %lu): the duplicated-handle lookup was not measured", GetLastError());
        verdict("INCONCLUSIVE", "DUPLICATE", index, id->device_id, reason);
        hd = NULL;
    } else {
        query_lookup(hd, op_id, &qd);
        print_lookup("on a handle duplicated from the originating instance", &qd);
        CloseHandle(hd);   /* before the cleanup: the duplicate references the same file object */
        hd = NULL;
        o = tas_lk_reply(TRUE, qd.status, qd.got, &qd.q, id->net_luid, TRUE, TRUE);
        if (executed && o == TAS_LK_PASS && o_origin == TAS_LK_PASS && memcmp(&qd.q.lookup, rec, sizeof(*rec)) != 0) {
            verdict("FAIL", "DUPLICATE", index, id->device_id, "FOUND, but a record other than the originating handle's: a duplicated "
                    "handle is the same open instance (#352 2026-11-17)");
        } else {
            lk_verdict("DUPLICATE", index, id->device_id, o, &qd, TRUE, executed, "handle duplicated from the originating instance");
        }
    }

    /* INSTANCE: an independent open instance on the same adapter, bound before the operation */
    query_lookup(h2, op_id, &qi);
    print_lookup("on an independent open instance of the same adapter", &qi);
    CloseHandle(h2);
    o = tas_lk_reply(TRUE, qi.status, qi.got, &qi.q, id->net_luid, TRUE, FALSE);
    lk_verdict("INSTANCE", index, id->device_id, o, &qi, FALSE, executed, "independent open instance, same adapter");

    /* OTHER_ADAPTER: an open instance bound to each other enumerated adapter */
    for (k = 0; k < g_nall; k++) {
        HANDLE ho;
        char who[96];

        if (g_all[k].net_luid == id->net_luid) {
            continue;
        }
        others++;
        sprintf_s(who, sizeof(who), "open instance bound to adapter:%u did=0x%04X", g_all[k].index, g_all[k].device_id);
        ho = open_bound(GENERIC_READ | GENERIC_WRITE, g_all[k].net_luid);
        if (ho == INVALID_HANDLE_VALUE) {
            sprintf_s(reason, sizeof(reason), "%s: cannot open and bind an instance to it: the cross-adapter lookup was not measured", who);
            verdict("INCONCLUSIVE", "OTHER_ADAPTER", g_all[k].index, g_all[k].device_id, reason);
            continue;
        }
        query_lookup(ho, op_id, &qo);
        CloseHandle(ho);
        print_lookup(who, &qo);
        o = tas_lk_reply(TRUE, qo.status, qo.got, &qo.q, g_all[k].net_luid, (g_all[k].capabilities & INTEL_CAP_TSN_TAS) != 0, FALSE);
        lk_verdict("OTHER_ADAPTER", g_all[k].index, g_all[k].device_id, o, &qo, FALSE, executed, who);
    }
    if (others == 0) {
        printf("[SKIP_UNSUPPORTED] %s-OTHER_ADAPTER/adapter:%u did=0x%04X: no other adapter enumerated: the cross-adapter lookup is not "
               "exercised\n", g_case, index, id->device_id);
    }
}

/* Case 1 (TC-TASAPI-014, the hardware RED of dbbe3bd): a real failed ACTIVATE on the originating open instance h, the Debug-only injected
 * first-write failure of #482 F1, and the lookup of its record */
static void run_failret_fault(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qbefore,
                              long long base, avb_u32 frame)
{
    AVB_TAS_OP_REQUEST op;
    IOCTL_VERSION version = {0};
    QUERY_READ qa;
    AVB_TAS_STATE s;
    TAS_LK_EXPECT x;
    DWORD br = 0, information = 0;
    LONG st;
    BOOL captured, build_known, state_ok, executed, restored;
    unsigned differing = 0, unread = 0;
    char status_text[96];

    build_known = DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &version, sizeof(version), &version, sizeof(version), &br, NULL) &&
                  br >= sizeof(version);   /* only a complete reply carries Flags */
    if (!build_known || (version.Flags & AVB_VERSION_FLAG_DEBUG_BUILD) == 0) {
        verdict("BLOCKED", "OPERATION", index, id->device_id, !build_known
                ? "GET_VERSION gave no complete reply: Debug or Release is unknown, so the failing operation is not sent"
                : "Release driver: the failing operation is the Debug-only injected write failure (debug_fault, #365 13.3); nothing is "
                  "sent and no lookup is judged. The Release-legal retrieval control is the separate case TC-TASAPI-014-STALE");
        CloseHandle(h2);
        return;
    }
    build_op(&op, id->net_luid, &qbefore->q, base, frame);
    op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
    op.debug_fault = FAULTV_FIRST_SCHEDULE_WRITE & AVB_TAS_DEBUG_FAULT_WRITE_MASK;   /* #482 F1: the first schedule write fails */
    printf("\n  --- #379: IOCTL_AVB_TAS_ACTIVATE_80C on the originating open instance, HOLD, the first schedule write fails (Debug driver) ---\n");
    printf("    request: op=0x%016llX pre=HOLD base=%lld cycle=%lld window=%lld..%lld ms frame=%u flags=0x%X (ACCEPT_UNVERIFIED: authorizes "
           "execution, not HARDWARE_VERIFIED) debug_fault=0x%X gen=%llu%s epoch=%llu%s\n", op.client_op_id, base, CYCLE_NS,
           WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS, frame, op.flags, op.debug_fault, op.expected_generation,
           op.expected_generation == 0 ? " (not reported)" : "", op.context_epoch, op.context_epoch == 0 ? " (not reported)" : "");
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &op, sizeof(op), &op, sizeof(op), &information);
    captured = st != AVB_NTSTATUS_UNAVAILABLE;
    tas_fv_status_text(captured, st, status_text, sizeof(status_text));
    printf("    operation: %s information=%lu\n", status_text, information);

    /* ORIGIN's query comes first, before any further mutation; its metadata and registers are also the operation's observed outcome */
    query_lookup(h, op.client_op_id, &qa);
    print_query("lookup on the originating instance", &qa);
    print_lookup("on the originating instance", &qa);
    state_ok = read_state(h, &s);
    if (state_ok) {
        print_state("after the operation", &s);
    }
    restoration_set_compare(qbefore, &qa, &differing, &unread);
    executed = captured && st != (LONG)STATUS_SUCCESS && information == 0 && query_valid(qbefore) && query_valid(&qa) &&
               qbefore->q.generation != 0 && qbefore->q.context_epoch != 0 && qa.q.context_epoch == qbefore->q.context_epoch &&
               qa.q.generation == qbefore->q.generation + 1;
    restored = executed && st == (LONG)STATUS_IO_DEVICE_ERROR && differing == 0 && unread == 0 && state_ok && s.armed == AVB_TAS_STATE_CLEAN;
    printf("    [EVIDENCE] operation: client_op_id=0x%016llX completion %s information=%lu; generation %llu -> %llu, epoch %llu -> %llu (query "
           "%s); restoration set %u of %u compared differ, %u of 17 unread; record %s\n", op.client_op_id, status_text, information,
           qbefore->q.generation, query_valid(&qa) ? qa.q.generation : 0ull, qbefore->q.context_epoch,
           query_valid(&qa) ? qa.q.context_epoch : 0ull, query_valid(&qa) ? "valid" : "not valid", differing, 17u - unread, unread,
           state_ok ? (s.armed == AVB_TAS_STATE_CLEAN ? "CLEAN" : "not CLEAN") : "unread");

    /* OPERATION: the failure control */
    if (restored) {
        verdict("PASS", "OPERATION", index, id->device_id, "a write-attempted failed operation: STATUS_IO_DEVICE_ERROR with no output, the "
                "generation advanced once in the same context, every restoration-set register as before, record CLEAN: FAILED_RESTORED "
                "observed independently (#365 13.4, R8); its record is owed (#352)");
    } else if (executed) {
        verdict("INCONCLUSIVE", "OPERATION", index, id->device_id, "a write-attempted failed operation (generation + 1, error completion "
                "with no output), but FAILED_RESTORED is not established independently (see the evidence line): the lookups are judged, "
                "the record's result and fields are not compared");
    } else {
        verdict("INCONCLUSIVE", "OPERATION", index, id->device_id, !captured ? "the raw NTSTATUS was not captured: no failed operation "
                "established" : "no write-attempted failed operation established (completion, output, or the generation + 1 in the same "
                "context missing; see the evidence line): no recording obligation is shown, the lookups are not judged");
    }

    /* #352 decision 2026-11-26, Debug F1: FAILED_RESTORED, stage SCHEDULE_WRITE, RESTORED (the record stayed CLEAN, so the mode write
     * did not reach the adapter), WRITE_ATTEMPTED only, no commit samples; the actual pair after the operation's own transition */
    ZeroMemory(&x, sizeof(x));
    x.client_op_id = op.client_op_id;
    x.net_luid = id->net_luid;
    x.context_epoch = executed ? qa.q.context_epoch : 0u;
    x.generation_after = executed ? qa.q.generation : 0u;
    x.outcome_known = restored;
    x.result = AVB_TAS_ACT_FAILED_RESTORED;
    x.operation = TAS_LK_X_OP_ACTIVATE;
    x.stage = TAS_LK_X_STAGE_SCHEDULE_WRITE;
    x.hw_effect = TAS_LK_X_EFFECT_RESTORED;
    x.op_flags = TAS_LK_X_FLAG_WRITE_ATTEMPTED;
    x.ntstatus_known = captured;
    x.ntstatus = st;
    fr_judge_lookups(h, h2, index, id, op.client_op_id, &qa, executed, &x);
}

/* Case 2 (TC-TASAPI-014-STALE, Release-legal; #352 decision 2026-11-26): a real prior mutation advances the pair, the test proves the
 * current pair, then an otherwise valid request carrying the old generation is refused STATE_CONFLICT at METADATA. Its record must carry
 * the actual current pair, never the stale request's */
static void run_failret_stale(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qbefore,
                              long long base, avb_u32 frame)
{
    AVB_TAS_OP_REQUEST prior, prior_sent, stale;
    QUERY_READ qp, qa;
    TAS_LK_EXPECT x;
    TAS_HOLD_CALL pc;
    TAS_ONE_COMMIT_CLASS pk;
    DWORD pinfo = 0, sinfo = 0;
    LONG pst, sst;
    BOOL pcap, scap, proved, refused, unchanged, executed;
    char reason[900], ptext[96], stext[96];

    /* PRIOR: a real write-attempted operation of the test's own (the accepted HOLD; Release serves it) */
    build_op(&prior, id->net_luid, &qbefore->q, base, frame);
    prior.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
    printf("\n  --- #379 STALE: a prior HOLD advances the pair, then a request with the old generation ---\n");
    printf("    prior request: op=0x%016llX pre=HOLD base=%lld flags=0x%X debug_fault=0 gen=%llu%s epoch=%llu%s\n", prior.client_op_id,
           base, prior.flags, prior.expected_generation, prior.expected_generation == 0 ? " (not reported)" : "", prior.context_epoch,
           prior.context_epoch == 0 ? " (not reported)" : "");
    prior_sent = prior;   /* the request as sent: the reply's bytes 0-135 are compared with it */
    pst = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &prior, sizeof(prior), &prior, sizeof(prior), &pinfo);
    pcap = pst != AVB_NTSTATUS_UNAVAILABLE;
    tas_fv_status_text(pcap, pst, ptext, sizeof(ptext));
    printf("    prior operation: %s information=%lu out_flags=0x%X reserved1=0x%X\n", ptext, pinfo, prior.out_flags, prior.reserved1);
    query(h, &qp);
    print_query("after the prior operation", &qp);
    ZeroMemory(&pc, sizeof(pc));
    pc.captured = pcap;
    pc.status = pst;
    pc.information = pinfo;
    pc.echoed = memcmp(&prior, &prior_sent, FIELD_OFFSET(AVB_TAS_OP_REQUEST, out_flags)) == 0;
    pc.out_flags = prior.out_flags;
    pc.reserved1 = prior.reserved1;
    pk = tas_one_commit(&pc, (prior_sent.flags & AVB_TAS_F_ACCEPT_UNVERIFIED) != 0, query_valid(qbefore), qbefore->q.limits.tier_hold,
                        qbefore->q.generation, qbefore->q.context_epoch, query_valid(&qp), qp.q.generation, qp.q.context_epoch);
    proved = pk == TAS_ONE_COMMIT_PASS;
    sprintf_s(reason, sizeof(reason), "%s; prior op 0x%016llX %s information %lu, bytes 0-135 %s, out_flags 0x%X reserved1 0x%X, tier_hold %u "
              "(pre-state query %s); pair (epoch %llu, generation %llu) -> (epoch %llu, generation %llu), query %s", tas_one_commit_name(pk),
              prior.client_op_id, ptext, pinfo, pc.echoed ? "as sent" : "changed", prior.out_flags, prior.reserved1,
              qbefore->q.limits.tier_hold, query_valid(qbefore) ? "valid" : "not valid", qbefore->q.context_epoch, qbefore->q.generation,
              query_valid(&qp) ? qp.q.context_epoch : 0ull, query_valid(&qp) ? qp.q.generation : 0ull, query_valid(&qp) ? "valid" : "not valid");
    if (!proved) {
        verdict(tas_one_commit_verdict(pk) == 1 ? "FAIL" : "INCONCLUSIVE", "PRIOR", index, id->device_id, reason);
        verdict("BLOCKED", "COMPLETION", index, id->device_id, "no real prior mutation with a proved current pair (see PRIOR): the stale "
                "request is not sent, no lookup is judged");
        CloseHandle(h2);
        return;
    }
    verdict("PASS", "PRIOR", index, id->device_id, reason);

    /* STALE: the old generation with the current epoch, otherwise as valid as the prior request */
    build_op(&stale, id->net_luid, &qbefore->q, base + CYCLE_NS, frame);
    stale.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;
    printf("    stale request: op=0x%016llX gen=%llu (stale; current %llu) epoch=%llu (current)\n", stale.client_op_id,
           stale.expected_generation, qp.q.generation, stale.context_epoch);
    sst = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &stale, sizeof(stale), &stale, sizeof(stale), &sinfo);
    scap = sst != AVB_NTSTATUS_UNAVAILABLE;
    tas_fv_status_text(scap, sst, stext, sizeof(stext));
    printf("    stale operation: %s information=%lu\n", stext, sinfo);

    /* ORIGIN's query comes first after it; its pair shows that nothing was written */
    query_lookup(h, stale.client_op_id, &qa);
    print_query("lookup on the originating instance", &qa);
    print_lookup("on the originating instance", &qa);
    refused = scap && sst == (LONG)STATUS_INVALID_DEVICE_STATE && sinfo == 0;
    unchanged = query_valid(&qa) && qa.q.context_epoch == qp.q.context_epoch && qa.q.generation == qp.q.generation;
    sprintf_s(reason, sizeof(reason), "%s information %lu; pair after it (epoch %llu, generation %llu), query %s", stext, sinfo,
              query_valid(&qa) ? qa.q.context_epoch : 0ull, query_valid(&qa) ? qa.q.generation : 0ull,
              query_valid(&qa) ? "valid" : "not valid");
    if (!scap) {
        verdict("INCONCLUSIVE", "COMPLETION", index, id->device_id, "the raw NTSTATUS of the stale request was not captured");
    } else if (refused && unchanged) {
        strcat_s(reason, sizeof(reason), ": refused with nothing written and the pair unchanged; NOT_CLEAN shares the status, the record "
                 "decides STATE_CONFLICT (R7 order: metadata before the clean state)");
        verdict("PASS", "COMPLETION", index, id->device_id, reason);
    } else if (refused) {
        strcat_s(reason, sizeof(reason), ": refused, but the pair is not shown unchanged (another writer or no valid query)");
        verdict("INCONCLUSIVE", "COMPLETION", index, id->device_id, reason);
    } else {
        strcat_s(reason, sizeof(reason), ": an otherwise valid request with a stale generation must be refused STATUS_INVALID_DEVICE_STATE "
                 "with no output, nothing written (#352 R1 L2, #365 13.3)");
        verdict("FAIL", "COMPLETION", index, id->device_id, reason);
    }
    executed = refused && unchanged;

    ZeroMemory(&x, sizeof(x));
    x.client_op_id = stale.client_op_id;
    x.net_luid = id->net_luid;
    x.context_epoch = executed ? qp.q.context_epoch : 0u;     /* the actual current pair the test proved, not the request's */
    x.generation_after = executed ? qp.q.generation : 0u;
    x.outcome_known = executed;
    x.result = AVB_TAS_ACT_STATE_CONFLICT;
    x.operation = TAS_LK_X_OP_ACTIVATE;
    x.stage = TAS_LK_X_STAGE_METADATA;
    x.hw_effect = TAS_LK_X_EFFECT_NONE;
    x.op_flags = 0u;
    x.ntstatus_known = scap;
    x.ntstatus = sst;
    fr_judge_lookups(h, h2, index, id, stale.client_op_id, &qa, executed, &x);
}

/* #379 TC-TASAPI-014 (--failure-retrieval), one case per run_adapter call: 1 the injected failure, 2 the stale generation */
static void run_failret(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qbefore,
                        long long base, avb_u32 frame)
{
    if (g_fr_case == 2) {
        run_failret_stale(h, h2, index, id, qbefore, base, frame);
    } else {
        run_failret_fault(h, h2, index, id, qbefore, base, frame);
    }
}

/* #352 duplicate refusal of the retained id (TC-TASAPI-020 DUPID_*): the lines, reported BLOCKED together when a prerequisite is missing */
static const char *const g_dupid_lines[] = { "DUPID_ORIGIN", "DUPID_SHARED", "DUPID_RECORD", "DUPID_PAIR" };

static void dupid_blocked(UINT32 index, avb_u16 did, const char *why)
{
    unsigned k;
    for (k = 0; k < ARRAYSIZE(g_dupid_lines); k++) {
        verdict("BLOCKED", g_dupid_lines[k], index, did, why);
    }
}

/** One repeat of the request exactly as first sent (*sent, never the output buffer) on hx: exactly STATUS_DUPLICATE_OBJECTID with
 *  Information 0 */
static void dupid_submit(const char *check, HANDLE hx, const char *via, const AVB_TAS_OP_REQUEST *sent, UINT32 index, avb_u16 did)
{
    AVB_TAS_OP_REQUEST d = *sent;
    DWORD information = 0;
    LONG st = avb_ioctl_ntstatus(hx, IOCTL_AVB_TAS_ACTIVATE_80C, &d, sizeof(d), &d, sizeof(d), &information);
    char status_text[96], reason[600];

    tas_fv_status_text(st != AVB_NTSTATUS_UNAVAILABLE, st, status_text, sizeof(status_text));
    sprintf_s(reason, sizeof(reason), "%s: repeat of op 0x%016llX (expected_generation %llu, now stale; epoch %llu): %s information %lu, "
              "expected exactly STATUS_DUPLICATE_OBJECTID (0x%08lX) with information 0%s", via, sent->client_op_id,
              sent->expected_generation, sent->context_epoch, status_text, information, (unsigned long)STATUS_DUPLICATE_OBJECTID,
              st == (LONG)STATUS_INVALID_DEVICE_STATE ? " (STATE_CONFLICT/NOT_CLEAN: admitted past step 1b)" : "");
    if (st == AVB_NTSTATUS_UNAVAILABLE) {
        verdict("INCONCLUSIVE", check, index, did, reason);
    } else {
        verdict(st == (LONG)STATUS_DUPLICATE_OBJECTID && information == 0 ? "PASS" : "FAIL", check, index, did, reason);
    }
}

/** DUPID_*: after a FOUND success record (qa), the retained id is repeated on the originating handle h and on a duplicate of it */
static void succret_dupid(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const AVB_TAS_OP_REQUEST *sent,
                          const QUERY_READ *qa)
{
    QUERY_READ qp, qq;
    HANDLE hd = NULL;
    BOOL rec_same;
    char reason[600];

    query_lookup(h, sent->client_op_id, &qp);   /* immediately before the repeats */
    if (!query_valid(&qp) || qp.q.lookup_result != AVB_TAS_LOOKUP_FOUND ||
        memcmp(&qp.q.lookup, &qa->q.lookup, sizeof(qa->q.lookup)) != 0) {
        sprintf_s(reason, sizeof(reason), "prerequisite: the retained record re-read unchanged immediately before the repeats (query ntstatus "
                  "0x%08lX, lookup_result %u, record %s): not established, nothing repeated", (unsigned long)qp.status,
                  query_valid(&qp) ? qp.q.lookup_result : 0u, query_valid(&qp) ? "differs or absent" : "not read");
        dupid_blocked(index, id->device_id, reason);
        return;
    }
    printf("\n  --- #352: the retained id repeated on the originating instance and on a duplicated handle (pair before: epoch %llu "
           "generation %llu) ---\n", qp.q.context_epoch, qp.q.generation);
    dupid_submit("DUPID_ORIGIN", h, "originating handle", sent, index, id->device_id);
    if (!DuplicateHandle(GetCurrentProcess(), h, GetCurrentProcess(), &hd, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
        sprintf_s(reason, sizeof(reason), "DuplicateHandle failed (error %lu): the repeat through a shared handle was not sent", GetLastError());
        verdict("INCONCLUSIVE", "DUPID_SHARED", index, id->device_id, reason);
    } else {
        dupid_submit("DUPID_SHARED", hd, "handle duplicated from the originating instance", sent, index, id->device_id);
        CloseHandle(hd);   /* before the cleanup: the duplicate references the same file object */
    }
    query_lookup(h, sent->client_op_id, &qq);
    print_lookup("on the originating instance after the repeats", &qq);
    rec_same = query_valid(&qq) && qq.q.lookup_result == AVB_TAS_LOOKUP_FOUND && memcmp(&qq.q.lookup, &qa->q.lookup, sizeof(qa->q.lookup)) == 0;
    sprintf_s(reason, sizeof(reason), "query after the repeats: ntstatus 0x%08lX lookup_result %u, record %s the one first retrieved",
              (unsigned long)qq.status, query_valid(&qq) ? qq.q.lookup_result : 0u,
              !query_valid(&qq) ? "not read:" : rec_same ? "byte-identical to" : "NOT identical to");
    verdict(!query_valid(&qq) ? "INCONCLUSIVE" : rec_same ? "PASS" : "FAIL", "DUPID_RECORD", index, id->device_id, reason);
    /* DUPID_PAIR (PR #539 review r4754602377): query_valid() checks only the reply envelope, and epoch or generation 0 means "not
     * reported" (avb_ioctl.h), never a value. The pair is compared only when both replies are valid and both report a non-zero epoch
     * and generation; otherwise INCONCLUSIVE, naming what is missing: two unreported pairs never PASS, reported -> unreported never FAIL */
    {
        const BOOL bv = query_valid(&qp), av = query_valid(&qq);
        char miss[200] = "";

        if (!bv) { strcat_s(miss, sizeof(miss), " before: reply not valid;"); }
        else {
            if (qp.q.context_epoch == 0) { strcat_s(miss, sizeof(miss), " before: epoch not reported;"); }
            if (qp.q.generation == 0) { strcat_s(miss, sizeof(miss), " before: generation not reported;"); }
        }
        if (!av) { strcat_s(miss, sizeof(miss), " after: reply not valid;"); }
        else {
            if (qq.q.context_epoch == 0) { strcat_s(miss, sizeof(miss), " after: epoch not reported;"); }
            if (qq.q.generation == 0) { strcat_s(miss, sizeof(miss), " after: generation not reported;"); }
        }
        sprintf_s(reason, sizeof(reason), "pair before the repeats (epoch %llu, generation %llu), after (epoch %llu, generation %llu)%s%s",
                  bv ? qp.q.context_epoch : 0ull, bv ? qp.q.generation : 0ull, av ? qq.q.context_epoch : 0ull, av ? qq.q.generation : 0ull,
                  miss[0] != 0 ? ": not measured (0 = not reported, never a value):" : "; an unchanged pair shows no write-attempted "
                  "transition (#352 R1 L7), not the absence of register reads", miss);
        if (miss[0] != 0) {
            verdict("INCONCLUSIVE", "DUPID_PAIR", index, id->device_id, reason);
        } else {
            verdict(qq.q.context_epoch == qp.q.context_epoch && qq.q.generation == qp.q.generation ? "PASS" : "FAIL", "DUPID_PAIR", index,
                    id->device_id, reason);
        }
    }
}

/* #352 eight-record FIFO and id reuse (TC-TASAPI-020 FIFO_*): A is the committed operation, B..I the further records */
static const char *const g_fifo_lines[] = { "FIFO_FILL", "FIFO_EIGHT", "FIFO_DUP", "FIFO_NINTH", "FIFO_REUSE", "FIFO_MEMBERS", "FIFO_PAIR" };
#define FIFO_IDS 9u

static void fifo_blocked(unsigned first, unsigned last, UINT32 index, avb_u16 did, const char *why)
{
    unsigned k;
    for (k = first; k <= last && k < ARRAYSIZE(g_fifo_lines); k++) {
        verdict("BLOCKED", g_fifo_lines[k], index, did, why);
    }
}

/** The request exactly as first sent, with another id */
static LONG fifo_send(HANDLE h, const AVB_TAS_OP_REQUEST *sent, avb_u64 op, DWORD *info)
{
    AVB_TAS_OP_REQUEST r = *sent;
    r.client_op_id = op;
    *info = 0;
    return avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &r, sizeof(r), &r, sizeof(r), info);
}

/** One lookup: 1 FOUND (*rec filled), 0 NOT_FOUND with the record all 0, -1 not measured, -2 any other answer */
static int fifo_fetch(HANDLE h, avb_u64 op, avb_u64 luid, AVB_TAS_OP_RECORD *rec)
{
    QUERY_READ q;
    query_lookup(h, op, &q);
    ZeroMemory(rec, sizeof(*rec));
    if (!query_valid(&q) || q.q.net_luid != luid) {
        return -1;
    }
    if (q.q.lookup_result == AVB_TAS_LOOKUP_FOUND) {
        *rec = q.q.lookup;
        return 1;
    }
    return (q.q.lookup_result == AVB_TAS_LOOKUP_NOT_FOUND && tas_lk_record_zero(&q.q.lookup)) ? 0 : -2;
}

/** The record of a stale-generation request (#352 decision 2026-11-26): STATE_CONFLICT at METADATA, NONE, flags 0, the measured pair
 *  and the completion's own NTSTATUS */
static BOOL fifo_stale_ok(const AVB_TAS_OP_RECORD *r, avb_u64 op, avb_u64 luid, avb_u64 epoch, avb_u64 gen, LONG st)
{
    TAS_LK_EXPECT x;
    TAS_LK_CONTENT c;

    ZeroMemory(&x, sizeof(x));
    x.client_op_id = op;
    x.net_luid = luid;
    x.context_epoch = epoch;
    x.generation_after = gen;
    x.outcome_known = TRUE;
    x.result = AVB_TAS_ACT_STATE_CONFLICT;
    x.operation = TAS_LK_X_OP_ACTIVATE;
    x.stage = TAS_LK_X_STAGE_METADATA;
    x.hw_effect = TAS_LK_X_EFFECT_NONE;
    x.op_flags = 0u;
    x.ntstatus_known = TRUE;
    x.ntstatus = st;
    c = tas_lk_content(r, &x);
    return c.mismatch == 0 && c.unmeasured == 0;
}

/** Membership: want[k] 1 = FOUND and byte-identical to ref[k], 0 = NOT_FOUND (all 0), -1 not checked here. Returns 1 as wanted,
 *  0 a measured difference, -1 a lookup not measured (and no difference). ev: the observation per id */
static int fifo_members(HANDLE h, const avb_u64 *ids, const int *want, const AVB_TAS_OP_RECORD *ref, avb_u64 luid, char *ev, size_t evn)
{
    AVB_TAS_OP_RECORD got;
    unsigned k;
    int bad = 0, unk = 0, r;
    char one[128];   /* longest token " X=NOT_FOUND(UNEXPECTED)" 24 characters; truncated, never aborting, if exceeded */

    ev[0] = 0;
    for (k = 0; k < FIFO_IDS; k++) {
        if (want[k] < 0) {
            continue;
        }
        r = fifo_fetch(h, ids[k], luid, &got);
        if (r == -1) {
            unk++;
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=?", 'A' + k);
        } else if (r == 1) {
            const BOOL same = want[k] == 1 && memcmp(&got, &ref[k], sizeof(got)) == 0;
            if (!same) { bad++; }
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=FOUND%s", 'A' + k, want[k] != 1 ? "(UNEXPECTED)" : same ? "(=)" : "(DIFFERS)");
        } else if (r == 0) {
            if (want[k] != 0) { bad++; }
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=NOT_FOUND%s", 'A' + k, want[k] != 0 ? "(UNEXPECTED)" : "");
        } else {
            bad++;
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=INVALID_ANSWER", 'A' + k);
        }
        strncat_s(ev, evn, one, _TRUNCATE);
    }
    return bad != 0 ? 0 : unk != 0 ? -1 : 1;
}

static const char *fifo_tag(int r)
{
    return r == 1 ? "PASS" : r == 0 ? "FAIL" : "INCONCLUSIVE";
}

/** FIFO_*: after the DUPID lines, on the originating instance h; sent is the committed request as first sent, qa its first lookup */
static void succret_fifo(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const AVB_TAS_OP_REQUEST *sent, const QUERY_READ *qa)
{
    const avb_u16 did = id->device_id;
    const avb_u64 luid = id->net_luid;
    avb_u64 ids[FIFO_IDS];
    AVB_TAS_OP_RECORD ref[FIFO_IDS], got;
    LONG st[FIFO_IDS];
    DWORD info[FIFO_IDS];
    int want[FIFO_IDS];
    QUERY_READ q0, q1;
    avb_u64 epoch, gen;
    unsigned k, bad, unk, stop = 0;
    int r;
    /* PR #540 review r4755715801: diagnostics of unexpected records must reach the verdict and the owned cleanup. Sized from the full
     * representable ranges: the longest FIFO_EIGHT token " X=FOUND(WRONG r%u s%u e%u f0x%X g%llu)" is 85 characters (10-digit u32,
     * 8-digit hex, 20-digit u64), the FIFO_EIGHT aggregate at most 17 + 7 * 85 = 612, a membership aggregate at most 9 * 24 = 216, the
     * longest reason (FIFO_EIGHT, 612 + 175) 787. Every write here truncates (_TRUNCATE) instead of invoking the secure-CRT
     * invalid-parameter handler, so even an unforeseen length only shortens the text */
    char ev[1024], reason[1600], one[128];

    ZeroMemory(ref, sizeof(ref));
    ZeroMemory(st, sizeof(st));
    ZeroMemory(info, sizeof(info));
    query_lookup(h, sent->client_op_id, &q0);
    if (!query_valid(&q0) || q0.q.lookup_result != AVB_TAS_LOOKUP_FOUND || memcmp(&q0.q.lookup, &qa->q.lookup, sizeof(q0.q.lookup)) != 0 ||
        q0.q.context_epoch == 0 || q0.q.generation == 0) {
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "prerequisite: the committed record A re-read unchanged with a reported pair (query ntstatus 0x%08lX, "
                  "lookup_result %u, epoch %llu, generation %llu; 0 = not reported): not established, nothing sent",
                  (unsigned long)q0.status, query_valid(&q0) ? q0.q.lookup_result : 0u, query_valid(&q0) ? q0.q.context_epoch : 0ull,
                  query_valid(&q0) ? q0.q.generation : 0ull);
        fifo_blocked(0, ARRAYSIZE(g_fifo_lines) - 1, index, did, reason);
        return;
    }
    epoch = q0.q.context_epoch;
    gen = q0.q.generation;
    ids[0] = sent->client_op_id;
    ref[0] = qa->q.lookup;
    for (k = 1; k < FIFO_IDS; k++) {
        ids[k] = next_op_id();   /* distinct, non-zero */
    }
    printf("\n  --- #352: eight-record FIFO and id reuse on the originating instance (pair epoch %llu generation %llu; requests carry "
           "the stale expected_generation %llu) ---\n", epoch, gen, sent->expected_generation);
    for (k = 0; k < FIFO_IDS; k++) {
        printf("    id %c = 0x%016llX\n", 'A' + k, ids[k]);
    }

    /* FIFO_FILL: B..H */
    bad = unk = 0;
    ev[0] = 0;
    for (k = 1; k <= 7; k++) {
        st[k] = fifo_send(h, sent, ids[k], &info[k]);
        if (st[k] == AVB_NTSTATUS_UNAVAILABLE) { unk++; }
        else if (st[k] != (LONG)STATUS_INVALID_DEVICE_STATE || info[k] != 0) { bad++; }
        _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=0x%08lX/%lu", 'A' + k, (unsigned long)st[k], info[k]);
        strncat_s(ev, sizeof(ev), one, _TRUNCATE);
    }
    _snprintf_s(reason, sizeof(reason), _TRUNCATE, "completions (ntstatus/information):%s; each must be exactly 0xC0000184 (STATE_CONFLICT) with information 0",
              ev);
    r = bad != 0 ? 0 : unk != 0 ? -1 : 1;
    verdict(fifo_tag(r), "FIFO_FILL", index, did, reason);
    if (r != 1) {
        fifo_blocked(1, 5, index, did, "the further records were not all observed as completed (see FIFO_FILL)");
        goto pair;
    }

    /* FIFO_EIGHT: A..H, the further records' contents judged once and kept as the reference */
    bad = unk = 0;
    ev[0] = 0;
    for (k = 0; k <= 7; k++) {
        r = fifo_fetch(h, ids[k], luid, &got);
        if (r == -1) {
            unk++;
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=?", 'A' + k);
        } else if (r != 1) {
            bad++;
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=%s", 'A' + k, r == 0 ? "NOT_FOUND" : "INVALID_ANSWER");
        } else if (k == 0) {
            const BOOL same = memcmp(&got, &ref[0], sizeof(got)) == 0;
            if (!same) { bad++; }
            _snprintf_s(one, sizeof(one), _TRUNCATE, " A=FOUND%s", same ? "(=)" : "(DIFFERS)");
        } else {
            const BOOL ok = fifo_stale_ok(&got, ids[k], luid, epoch, gen, st[k]);
            if (!ok) { bad++; }
            ref[k] = got;
            _snprintf_s(one, sizeof(one), _TRUNCATE, " %c=FOUND(%s r%u s%u e%u f0x%X g%llu)", 'A' + k, ok ? "ok" : "WRONG", got.result, got.stage,
                      got.hw_effect, got.op_flags, got.generation_after);
        }
        strncat_s(ev, sizeof(ev), one, _TRUNCATE);
    }
    _snprintf_s(reason, sizeof(reason), _TRUNCATE, "%s; A byte-identical to its first retrieval, B..H STATE_CONFLICT 12, stage 5, effect 1, flags 0, "
              "epoch %llu, generation %llu, ntstatus 0xC0000184", ev, epoch, gen);
    r = bad != 0 ? 0 : unk != 0 ? -1 : 1;
    verdict(fifo_tag(r), "FIFO_EIGHT", index, did, reason);
    if (r != 1) {
        fifo_blocked(2, 5, index, did, "eight retained records were not established (see FIFO_EIGHT)");
        goto pair;
    }

    /* FIFO_DUP: B repeated; no displacement */
    {
        DWORD di = 0;
        LONG ds = fifo_send(h, sent, ids[1], &di);
        for (k = 0; k < FIFO_IDS; k++) { want[k] = k <= 7 ? 1 : -1; }
        r = fifo_members(h, ids, want, ref, luid, ev, sizeof(ev));
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "B repeated: ntstatus 0x%08lX information %lu (exactly 0xC000022A, 0 required); afterwards:%s",
                  (unsigned long)ds, di, ev);
        if ((ds != AVB_NTSTATUS_UNAVAILABLE && (ds != (LONG)STATUS_DUPLICATE_OBJECTID || di != 0)) || r == 0) {
            r = 0;
        } else if (ds == AVB_NTSTATUS_UNAVAILABLE || r == -1) {
            r = -1;
        }
        verdict(fifo_tag(r), "FIFO_DUP", index, did, reason);
        if (r != 1) {
            fifo_blocked(3, 5, index, did, "the duplicate refusal without displacement was not shown (see FIFO_DUP)");
            goto pair;
        }
    }

    /* FIFO_NINTH: I published, A evicted */
    st[8] = fifo_send(h, sent, ids[8], &info[8]);
    {
        int ri = fifo_fetch(h, ids[8], luid, &got);
        const BOOL iok = ri == 1 && fifo_stale_ok(&got, ids[8], luid, epoch, gen, st[8]);
        if (ri == 1) { ref[8] = got; }
        for (k = 0; k < FIFO_IDS; k++) { want[k] = k == 0 ? 0 : k <= 7 ? 1 : -1; }
        r = fifo_members(h, ids, want, ref, luid, ev, sizeof(ev));
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "I: ntstatus 0x%08lX information %lu (exactly 0xC0000184, 0), its record %s; then%s",
                  (unsigned long)st[8], info[8], ri == 1 ? (iok ? "FOUND with the expected contents" : "FOUND, WRONG contents") :
                  ri == 0 ? "NOT_FOUND" : ri == -1 ? "not measured" : "an invalid answer", ev);
        if ((st[8] != AVB_NTSTATUS_UNAVAILABLE && (st[8] != (LONG)STATUS_INVALID_DEVICE_STATE || info[8] != 0)) || (ri == 1 && !iok) ||
            ri == 0 || ri == -2 || r == 0) {
            r = 0;
        } else if (st[8] == AVB_NTSTATUS_UNAVAILABLE || ri == -1 || r == -1) {
            r = -1;
        }
        verdict(fifo_tag(r), "FIFO_NINTH", index, did, reason);
        if (r != 1) {
            fifo_blocked(4, 5, index, did, "the eviction of the oldest record was not shown (see FIFO_NINTH)");
            goto pair;
        }
    }

    /* FIFO_REUSE: A's evicted id is admitted again */
    st[0] = fifo_send(h, sent, ids[0], &info[0]);
    {
        int ra = fifo_fetch(h, ids[0], luid, &got);
        const BOOL aok = ra == 1 && fifo_stale_ok(&got, ids[0], luid, epoch, gen, st[0]);
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "A's id sent again: ntstatus 0x%08lX information %lu (exactly 0xC0000184, 0: admitted; "
                  "0xC000022A would be a refused reuse); its record %s (result %u stage %u effect %u flags 0x%X epoch %llu generation %llu; "
                  "the evicted record was COMMITTED 0)", (unsigned long)st[0], info[0],
                  ra == 1 ? (aok ? "FOUND with the expected STATE_CONFLICT contents" : "FOUND, WRONG contents") : ra == 0 ? "NOT_FOUND" :
                  ra == -1 ? "not measured" : "an invalid answer", got.result, got.stage, got.hw_effect, got.op_flags, got.context_epoch,
                  got.generation_after);
        if ((st[0] != AVB_NTSTATUS_UNAVAILABLE && (st[0] != (LONG)STATUS_INVALID_DEVICE_STATE || info[0] != 0)) || (ra == 1 && !aok) ||
            ra == 0 || ra == -2) {
            r = 0;
        } else if (st[0] == AVB_NTSTATUS_UNAVAILABLE || ra == -1) {
            r = -1;
        } else {
            r = 1;
        }
        if (ra == 1) { ref[0] = got; }
        verdict(fifo_tag(r), "FIFO_REUSE", index, did, reason);
        if (r != 1) {
            fifo_blocked(5, 5, index, did, "the reused record was not established (see FIFO_REUSE)");
            goto pair;
        }
    }

    /* FIFO_MEMBERS: B displaced by the reuse; C..I and the reused A retained */
    for (k = 0; k < FIFO_IDS; k++) { want[k] = k == 1 ? 0 : 1; }
    r = fifo_members(h, ids, want, ref, luid, ev, sizeof(ev));
    _snprintf_s(reason, sizeof(reason), _TRUNCATE, "after the reuse:%s (B NOT_FOUND as the oldest, C..I byte-identical, A the reused record)", ev);
    verdict(fifo_tag(r), "FIFO_MEMBERS", index, did, reason);

pair:
    query_lookup(h, 0, &q1);
    {
        const BOOL after_ok = query_valid(&q1) && q1.q.context_epoch != 0 && q1.q.generation != 0;
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "pair before B (epoch %llu, generation %llu), after the last lookup (epoch %llu, generation %llu)%s",
                  epoch, gen, query_valid(&q1) ? q1.q.context_epoch : 0ull, query_valid(&q1) ? q1.q.generation : 0ull,
                  after_ok ? "; an unchanged pair shows no write-attempted transition (#352 R1 L7), not the absence of register reads" :
                  ": after not measured (reply not valid or 0 = not reported)");
        verdict(!after_ok ? "INCONCLUSIVE" : (q1.q.context_epoch == epoch && q1.q.generation == gen) ? "PASS" : "FAIL", "FIFO_PAIR",
                index, did, reason);
    }
    (void)stop;
}

/* #352 duplicate refusal while the original is in flight (TC-TASAPI-020 INFLIGHT_*): the lines, reported together when a prerequisite
 * is missing */
static const char *const g_inflight_lines[] = { "INFLIGHT_HELD", "INFLIGHT_DUP", "INFLIGHT_ORIGINAL" };

/* The case run as the ownership control (INFLIGHT_ARM_OWNER): what its own setup did. NULL: the case's real run */
typedef struct {
    BOOL arm_sent;        /* the case reached its ARM */
    LONG arm_st;          /* that ARM's NTSTATUS */
    DWORD arm_info;       /* and its Information */
    BOOL anything_sent;   /* the held reseed, the original or the duplicate was started */
} INFLIGHT_CTL;

/** A line of the case: a verdict in its real run; in the control run evidence only, never a verdict */
static void inflight_verdict(const INFLIGHT_CTL *ctl, const char *tag, const char *line, UINT32 index, avb_u16 did, const char *why)
{
    if (ctl == NULL) {
        verdict(tag, line, index, did, why);
    } else {
        printf("    [EVIDENCE] ownership control, not a verdict: %s would be %s (adapter:%u did=0x%04X): %s\n", line, tag, index, did, why);
    }
}

static void inflight_all(const INFLIGHT_CTL *ctl, const char *tag, UINT32 index, avb_u16 did, const char *why)
{
    unsigned k;
    for (k = 0; k < ARRAYSIZE(g_inflight_lines); k++) {
        inflight_verdict(ctl, tag, g_inflight_lines[k], index, did, why);
    }
}

#ifndef NDEBUG
#define INFLIGHT_RESULT_NONE 0xFFFFFFFFu   /* the hold control's activate_result: none or not completed */

/** A new open instance bound to luid with an asynchronous file object (FILE_FLAG_OVERLAPPED). The I/O manager serializes the requests of a
 *  synchronous file object, so through handles sharing one a second request cannot reach the driver while the first is still in its
 *  handler; through handles sharing this one it can. Every request on it goes through avb_ioctl_ntstatus (an event of its own per call) */
static HANDLE open_bound_async(avb_u64 luid, LONG *bind_st, DWORD *open_error)
{
    AVB_OPEN_BY_LUID_REQUEST bind = {0};
    DWORD info = 0;
    HANDLE h = CreateFileA(DEVICE_NAME, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
                           FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OVERLAPPED, NULL);

    *bind_st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    *open_error = (h == INVALID_HANDLE_VALUE) ? GetLastError() : 0;
    if (h == INVALID_HANDLE_VALUE) {
        return h;
    }
    bind.version = AVB_OPEN_BY_LUID_VERSION;
    bind.net_luid = luid;
    *bind_st = avb_ioctl_ntstatus(h, IOCTL_AVB_OPEN_ADAPTER_BY_LUID, &bind, sizeof(bind), &bind, sizeof(bind), &info);
    if (*bind_st != 0) {
        CloseHandle(h);
        return INVALID_HANDLE_VALUE;
    }
    return h;
}
#endif

/** INFLIGHT_*: after the FIFO lines, on a new asynchronous open instance O of the same adapter and binding (the originating instance's
 *  store is not touched). sent is the committed request as first sent: with a new id it is the qualified stale-generation refusal, decided
 *  only under the TAS metadata order lock and programming nothing. A Debug PHC reseed hold (#505: PHC_OFFSET_ADJUST +META_OFFSET_NS in an
 *  owned worker, as META-002) owns that lock; the original is admitted on O (step 1b reservation, then the control's arrival marker) and
 *  waits for it, and the identical request is sent through a handle duplicated from O while the hold is still on */
static void succret_inflight(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const AVB_TAS_OP_REQUEST *sent, INFLIGHT_CTL *ctl)
{
#ifdef NDEBUG
    (void)h; (void)sent;
    inflight_all(ctl, "INCONCLUSIVE", index, id->device_id, "Release build: the #505 hold control is Debug-only, so this test cannot hold an "
                 "original in flight; the path is not exercised here (never PASS, no finding about Release)");
#else
    const avb_u16 did = id->device_id;
    const avb_u64 luid = id->net_luid;
    IOCTL_VERSION ver = {0};
    AVB_DEBUG_PHC_HOLD_REQUEST armed, q2, q3, r, d;
    HOLDCTL_PHC_JOB job, reseed;
    META_RACE_ACT act, done;
    OWNED_OP *wp, *wa;
    QUERY_READ qp, qf;
    AVB_TAS_OP_RECORD rec;
    AVB_TAS_OP_REQUEST dup;
    HANDLE ho, hd = NULL;
    DWORD br = 0, info = 0, i2 = 0, i3 = 0, dinfo = 0, oerr = 0, derr = 0, t0;
    LONG st, st2 = (LONG)AVB_NTSTATUS_UNAVAILABLE, st3 = (LONG)AVB_NTSTATUS_UNAVAILABLE, stq, bst, dst = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    BOOL holding = FALSE, started = FALSE, arrived = FALSE, dup_sent = FALSE, behind = FALSE, before = FALSE, decided, held, o_ok, attributed;
    BOOL arm_owned;   /* this invocation acquired the hold control (PR #541 review r4757422318) */
    TAS_LK_EXPECT x;
    TAS_LK_CONTENT c = { 0u, 0u };
    TAS_LK_OUT o = TAS_LK_INCONCLUSIVE;
    int pre, fr = -1;
    unsigned polls = 0;
    char miss[600], reason[1600];

    if (!DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &ver, sizeof(ver), &ver, sizeof(ver), &br, NULL) || br < sizeof(ver) ||
        !(ver.Flags & AVB_VERSION_FLAG_DEBUG_BUILD)) {
        inflight_all(ctl, "INCONCLUSIVE", index, did, "no Debug driver (GET_VERSION): the #505 hold control is not served, so no original can be "
                     "held in flight; not exercised (never PASS)");
        return;
    }
    query_lookup(h, 0, &qp);
    if (!query_valid(&qp) || qp.q.context_epoch == 0 || qp.q.generation == 0 || qp.q.generation == sent->expected_generation) {
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "prerequisite: a reported pair on which the request as first sent is stale (query "
                    "ntstatus 0x%08lX, epoch %llu, generation %llu; the request's generation %llu; 0 = not reported): not established, "
                    "nothing sent", (unsigned long)qp.status, query_valid(&qp) ? qp.q.context_epoch : 0ull,
                    query_valid(&qp) ? qp.q.generation : 0ull, sent->expected_generation);
        inflight_all(ctl, "BLOCKED", index, did, reason);
        return;
    }
    ho = open_bound_async(luid, &bst, &oerr);
    if (ho == INVALID_HANDLE_VALUE) {
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "prerequisite: the asynchronous open instance O was not opened and bound (open error "
                    "%lu, bind ntstatus 0x%08lX): nothing sent", oerr, (unsigned long)bst);
        inflight_all(ctl, "BLOCKED", index, did, reason);
        return;
    }
    if (!DuplicateHandle(GetCurrentProcess(), ho, GetCurrentProcess(), &hd, 0, FALSE, DUPLICATE_SAME_ACCESS)) {
        derr = GetLastError();
        CloseHandle(ho);
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "prerequisite: DuplicateHandle of O failed (error %lu): no second handle shares O's "
                    "file object, nothing sent", derr);
        inflight_all(ctl, "BLOCKED", index, did, reason);
        return;
    }
    ZeroMemory(&act, sizeof(act));
    act.op = *sent;
    act.op.client_op_id = next_op_id();
    act.st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    pre = fifo_fetch(hd, act.op.client_op_id, luid, &rec);   /* O is new: no record of the id before the original */
    wp = owned_op_new(&g_ops, luid);
    wa = owned_op_new(&g_ops, luid);
    printf("\n  --- #352: duplicate refusal while the original is in flight, on a new asynchronous open instance O (pair epoch %llu "
           "generation %llu; the requests carry the stale expected_generation %llu); id 0x%016llX ---\n", qp.q.context_epoch,
           qp.q.generation, sent->expected_generation, act.op.client_op_id);
    printf("    [EVIDENCE] O bound (ntstatus 0x%08lX) and duplicated; lookup of the id on O before the original: %s\n", (unsigned long)bst,
           pre == 0 ? "NOT_FOUND, all 0 (no record)" : pre == 1 ? "FOUND" : pre == -1 ? "not measured" : "invalid answer");
    if (pre != 0 || wp == NULL || wa == NULL) {
        CloseHandle(ho);
        CloseHandle(hd);
        inflight_all(ctl, "BLOCKED", index, did, pre != 0 ? "prerequisite: O not shown to hold no record of the new id before the original (see "
                     "the lookup above): nothing sent" : "no memory to own the operations: nothing sent");
        return;
    }

    ZeroMemory(&q2, sizeof(q2));
    ZeroMemory(&q3, sizeof(q3));
    st = holdctl(h, AVB_DEBUG_PHC_HOLD_ARM, META_RACE_HOLD_MS, META_RACE_ARM_MS, &armed, &info);
    holdctl_print("ARM", st, info, &armed);
    if (ctl != NULL) {
        ctl->arm_sent = TRUE;
        ctl->arm_st = st;
        ctl->arm_info = info;
    }
    /* Acquired only by a successful, complete reply naming a valid ARMED arm; a refused ARM's buffer still holds the request and is no
     * evidence. Only an owned arm is used and only an owned arm is disarmed: DISARM acts on the adapter's current arm, whoever armed it */
    arm_owned = st == 0 && info == sizeof(armed) && armed.state == AVB_DEBUG_PHC_HOLD_ARMED && armed.arm_id != 0;
    if (arm_owned) {
        ZeroMemory(&job, sizeof(job));
        job.luid = luid;
        job.offset_ns = META_OFFSET_NS;
        t0 = GetTickCount();
        if (owned_worker_start(&wp->worker, holdctl_phc_worker, &job, sizeof(job))) {
            while (!holding && GetTickCount() - t0 < META_RACE_HOLDING_MS) {
                stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
                polls++;
                holding = stq == 0 && r.arm_id == armed.arm_id && r.state == AVB_DEBUG_PHC_HOLD_HOLDING;
                if (!holding) { Sleep(1); }
            }
        }
    }
    if (holding) {
        act.h = ho;   /* from here the worker owns ho and closes it after its request */
        started = owned_worker_start(&wa->worker, meta_race_activate, &act, sizeof(act));
    }
    if (!started) {
        CloseHandle(ho);
    }
    /* The original's admission: its arrival marker (set only after its reservation) while the hold is still on */
    t0 = GetTickCount();
    while (started && !arrived && GetTickCount() - t0 < META_RACE_HOLDING_MS) {
        st2 = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q2, &i2);
        if (st2 != 0 || q2.arm_id != armed.arm_id || q2.hold_end_seq != 0) {
            break;   /* unreadable, or the hold already ended: no overlap to build on */
        }
        arrived = q2.activate_arrival_seq != 0 && q2.activate_op_id == act.op.client_op_id && q2.activate_result == INFLIGHT_RESULT_NONE;
        if (!arrived) { Sleep(1); }
    }
    if (arrived) {
        dup = act.op;   /* the identical request: the same id and the same stale pair */
        dst = avb_ioctl_ntstatus(hd, IOCTL_AVB_TAS_ACTIVATE_80C, &dup, sizeof(dup), &dup, sizeof(dup), &dinfo);
        dup_sent = TRUE;
        st3 = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q3, &i3);   /* the first call after the duplicate returned */
        behind = st3 == 0 && q3.arm_id == armed.arm_id && q3.state == AVB_DEBUG_PHC_HOLD_HOLDING && q3.hold_end_seq == 0 &&
                 q3.activate_arrival_seq == q2.activate_arrival_seq && q3.activate_op_id == act.op.client_op_id &&
                 q3.activate_result == INFLIGHT_RESULT_NONE;
        before = q2.hold_begin_seq != 0 && q2.hold_begin_seq < q2.activate_arrival_seq;
    }
    if (arm_owned) {
        (void)holdctl(h, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &d, &info);   /* our arm if still unused; no-op while HOLDING or after it */
    }
    (void)owned_worker_wait(&wa->worker, META_RACE_WORKER_MS);
    (void)owned_worker_wait(&wp->worker, META_RACE_WORKER_MS);
    ZeroMemory(&done, sizeof(done));
    done.st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    ZeroMemory(&reseed, sizeof(reseed));
    reseed.st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    if (wa->worker.state == OWNED_WORKER_DONE) { done = *(const META_RACE_ACT *)owned_worker_result(&wa->worker); }
    if (wp->worker.state == OWNED_WORKER_DONE) { reseed = *(const HOLDCTL_PHC_JOB *)owned_worker_result(&wp->worker); }
    stq = holdctl(h, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &r, &info);
    query_lookup(hd, act.op.client_op_id, &qf);   /* O's store, through the duplicated handle */
    CloseHandle(hd);
    if (ctl != NULL) {
        ctl->anything_sent = wp->worker.state != OWNED_WORKER_NONE || started || dup_sent;
    }

    holdctl_print("QUERY at the original's arrival", st2, i2, &q2);
    holdctl_print("QUERY after the duplicate returned", st3, i3, &q3);
    holdctl_print("QUERY after both operations", stq, info, &r);
    printf("    [EVIDENCE] HOLDING observed=%d after %u polls; PHC_OFFSET_ADJUST %+lld ns: started=%d ended=%d ntstatus=0x%08lX status=0x%X "
           "%lu ms; original on O: sent=%d ended=%d ntstatus=0x%08lX information=%lu; duplicate through the handle duplicated from O: "
           "sent=%d ntstatus=0x%08lX information=%lu\n", holding, polls, (long long)META_OFFSET_NS, wp->worker.state != OWNED_WORKER_NONE,
           wp->worker.state == OWNED_WORKER_DONE, (unsigned long)reseed.st, reseed.status, (unsigned long)reseed.ms, started,
           wa->worker.state == OWNED_WORKER_DONE, (unsigned long)done.st, (unsigned long)done.information, dup_sent, (unsigned long)dst,
           (unsigned long)dinfo);
    print_query("lookup through the handle duplicated from O", &qf);
    print_lookup("through the handle duplicated from O", &qf);

    /* INFLIGHT_HELD: the original's reservation active and its publication still ahead across the duplicate's whole call */
    decided = stq == 0 && r.arm_id == armed.arm_id && r.state == AVB_DEBUG_PHC_HOLD_RELEASED && r.hold_end_seq != 0 &&
              r.activate_arrival_seq == q2.activate_arrival_seq && r.activate_op_id == act.op.client_op_id &&
              r.activate_result == AVB_TAS_ACT_STATE_CONFLICT && r.activate_commit_seq == 0 && r.net_luid == luid &&
              r.context_epoch == qp.q.context_epoch;
    held = arrived && behind && before && decided;
    miss[0] = 0;
    if (!holding) {
        strncat_s(miss, sizeof(miss), " no HOLDING observed (ARM or the held reseed);", _TRUNCATE);
    } else if (!started) {
        strncat_s(miss, sizeof(miss), " the original was not started;", _TRUNCATE);
    } else if (!arrived) {
        strncat_s(miss, sizeof(miss), " the original's arrival was not observed while the hold was on;", _TRUNCATE);
    } else {
        if (!behind) {
            strncat_s(miss, sizeof(miss), " after the duplicate returned, the hold was not shown still on with the original unfinished;", _TRUNCATE);
        }
        if (!before) {
            strncat_s(miss, sizeof(miss), " the hold was not shown to begin before the arrival;", _TRUNCATE);
        }
    }
    if (started && !decided) {
        strncat_s(miss, sizeof(miss), " the final markers do not show the original decided STATE_CONFLICT after the released hold in this "
                  "context;", _TRUNCATE);
    }
    _snprintf_s(reason, sizeof(reason), _TRUNCATE, "markers: hold %llu..%llu, arrival %llu (op 0x%016llX); after the duplicate state %u, hold "
                "end %llu, result 0x%X; final state %u, result 0x%X, commit %llu, epoch %llu%s%s", q2.hold_begin_seq, r.hold_end_seq,
                q2.activate_arrival_seq, q2.activate_op_id, q3.state, q3.hold_end_seq, q3.activate_result, r.state, r.activate_result,
                r.activate_commit_seq, r.context_epoch, held ? ": the original held its reservation, unpublished, across the duplicate's "
                "whole call" : ": overlap not established:", held ? "" : miss);
    inflight_verdict(ctl, held ? "PASS" : "INCONCLUSIVE", "INFLIGHT_HELD", index, did, reason);

    /* INFLIGHT_DUP */
    if (!dup_sent) {
        inflight_verdict(ctl, "BLOCKED", "INFLIGHT_DUP", index, did, "prerequisite: the original was not observed admitted while the hold was on (see "
                "INFLIGHT_HELD): no duplicate sent");
    } else {
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "duplicate through the handle duplicated from O: ntstatus 0x%08lX information %lu; "
                    "must be exactly 0xC000022A (STATUS_DUPLICATE_OBJECTID) with information 0", (unsigned long)dst, (unsigned long)dinfo);
        if (dst == (LONG)AVB_NTSTATUS_UNAVAILABLE) {
            strncat_s(reason, sizeof(reason), ": the completion was not captured", _TRUNCATE);
            inflight_verdict(ctl, "INCONCLUSIVE", "INFLIGHT_DUP", index, did, reason);
        } else if (dst != (LONG)STATUS_DUPLICATE_OBJECTID || dinfo != 0) {
            strncat_s(reason, sizeof(reason), ": sent after the original's admission was observed, the id reserved or retained on O", _TRUNCATE);
            inflight_verdict(ctl, "FAIL", "INFLIGHT_DUP", index, did, reason);
        } else if (!held) {
            strncat_s(reason, sizeof(reason), ": refused, but the overlap is not established (see INFLIGHT_HELD), so it may have met a "
                      "retained record", _TRUNCATE);
            inflight_verdict(ctl, "INCONCLUSIVE", "INFLIGHT_DUP", index, did, reason);
        } else {
            strncat_s(reason, sizeof(reason), ": refused while the original held the id", _TRUNCATE);
            inflight_verdict(ctl, "PASS", "INFLIGHT_DUP", index, did, reason);
        }
    }

    /* INFLIGHT_ORIGINAL */
    if (!started) {
        inflight_verdict(ctl, "BLOCKED", "INFLIGHT_ORIGINAL", index, did, "prerequisite: no HOLDING observed, the original was not sent (see INFLIGHT_HELD)");
    } else if (wa->worker.state != OWNED_WORKER_DONE) {
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "the original did not end within %u ms: its completion and record are not established "
                    "(the owned cleanup waits for it)", META_RACE_WORKER_MS);
        inflight_verdict(ctl, "INCONCLUSIVE", "INFLIGHT_ORIGINAL", index, did, reason);
    } else {
        if (query_valid(&qf) && qf.q.net_luid == luid) {
            fr = qf.q.lookup_result == AVB_TAS_LOOKUP_FOUND ? 1 :
                 (qf.q.lookup_result == AVB_TAS_LOOKUP_NOT_FOUND && tas_lk_record_zero(&qf.q.lookup)) ? 0 : -2;
        }
        o_ok = done.st == (LONG)STATUS_INVALID_DEVICE_STATE && done.information == 0;
        /* The expected pair is the one measured after the completion, attributed only when reported (non-zero) in the context measured
         * before the hold; otherwise epoch and generation are not established (never taken from the request or the judged record) */
        attributed = query_valid(&qf) && qf.q.context_epoch != 0 && qf.q.generation != 0 && qf.q.context_epoch == qp.q.context_epoch;
        ZeroMemory(&x, sizeof(x));
        x.client_op_id = act.op.client_op_id;
        x.net_luid = luid;
        x.context_epoch = attributed ? qf.q.context_epoch : 0u;
        x.generation_after = attributed ? qf.q.generation : 0u;
        x.outcome_known = TRUE;
        x.result = AVB_TAS_ACT_STATE_CONFLICT;
        x.operation = TAS_LK_X_OP_ACTIVATE;
        x.stage = TAS_LK_X_STAGE_METADATA;
        x.hw_effect = TAS_LK_X_EFFECT_NONE;
        x.op_flags = 0u;
        x.ntstatus_known = done.st != (LONG)AVB_NTSTATUS_UNAVAILABLE;
        x.ntstatus = done.st;
        if (fr == 1) {
            c = tas_lk_content(&qf.q.lookup, &x);
            o = tas_lk_content_out(c, 0xFFFFFFFFu);
        }
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "original: ntstatus 0x%08lX information %lu (must be exactly 0xC0000184 with 0); its id "
                    "through the handle duplicated from O: %s, result %u ntstatus 0x%08X stage %u effect %u flags 0x%X pair (epoch %llu, "
                    "generation %llu); the query's pair (epoch %llu, generation %llu), before the hold (epoch %llu, generation %llu); "
                    "fields differing 0x%X, not established 0x%X",
                    (unsigned long)done.st, (unsigned long)done.information,
                    fr == 1 ? "FOUND" : fr == 0 ? "NOT_FOUND" : fr == -1 ? "not measured" : "invalid answer", qf.q.lookup.result,
                    qf.q.lookup.ntstatus, qf.q.lookup.stage, qf.q.lookup.hw_effect, qf.q.lookup.op_flags, qf.q.lookup.context_epoch,
                    qf.q.lookup.generation_after, query_valid(&qf) ? qf.q.context_epoch : 0ull, query_valid(&qf) ? qf.q.generation : 0ull,
                    qp.q.context_epoch, qp.q.generation, c.mismatch, c.unmeasured);
        if ((done.st != (LONG)AVB_NTSTATUS_UNAVAILABLE && !o_ok) || fr == 0 || fr == -2 || (fr == 1 && o == TAS_LK_FAIL)) {
            strncat_s(reason, sizeof(reason), ": not the original's own completion and record (STATE_CONFLICT 12, METADATA 5, NONE 1, flags "
                      "0, its NTSTATUS, the attributed pair)", _TRUNCATE);
            inflight_verdict(ctl, "FAIL", "INFLIGHT_ORIGINAL", index, did, reason);
        } else if (done.st == (LONG)AVB_NTSTATUS_UNAVAILABLE || fr == -1 || o != TAS_LK_PASS) {
            strncat_s(reason, sizeof(reason), attributed ? ": a measurement is missing (completion, lookup or a record field), not a pass" :
                      ": the lookup reply or its pair after the completion is not reported, or that pair is not in the context measured "
                      "before the hold, so epoch and generation are not established: not a pass", _TRUNCATE);
            inflight_verdict(ctl, "INCONCLUSIVE", "INFLIGHT_ORIGINAL", index, did, reason);
        } else if (!held) {
            strncat_s(reason, sizeof(reason), ": completion and record as required, but the hold across the duplicate is not established "
                      "(see INFLIGHT_HELD)", _TRUNCATE);
            inflight_verdict(ctl, "INCONCLUSIVE", "INFLIGHT_ORIGINAL", index, did, reason);
        } else {
            strncat_s(reason, sizeof(reason), ": completed after the release; its record is retrievable through the duplicated handle and "
                      "carries the original's own completion, not the duplicate's", _TRUNCATE);
            inflight_verdict(ctl, "PASS", "INFLIGHT_ORIGINAL", index, did, reason);
        }
    }
#endif
}

/** INFLIGHT_ARM_OWNER (PR #541 review r4757422318): the in-flight case's own setup and cleanup, run as a control while a separate client
 *  (its own open instance of the same adapter) holds an unused ARMED hold control. The case's ARM must be refused (STATUS_DEVICE_BUSY),
 *  nothing may be sent, and afterwards the separate client's arm must be unchanged (ARMED, the same arm_id and armed marker, no hold
 *  begun); the separate client then releases it itself. No PHC write: no reseed runs while the arm is unused */
static void succret_inflight_owner(HANDLE h, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const AVB_TAS_OP_REQUEST *sent)
{
#ifdef NDEBUG
    (void)h; (void)sent;
    verdict("INCONCLUSIVE", "INFLIGHT_ARM_OWNER", index, id->device_id, "Release build: the #505 hold control is Debug-only; the ownership "
            "control is not exercised here (never PASS, no finding about Release)");
#else
    const avb_u16 did = id->device_id;
    IOCTL_VERSION ver = {0};
    AVB_DEBUG_PHC_HOLD_REQUEST fa, q, rel;
    INFLIGHT_CTL ctl;
    HANDLE hf;
    DWORD br = 0, info = 0, qinfo = 0, rinfo = 0;
    LONG st, stq, str = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    BOOL kept, released = FALSE;
    char reason[1200];

    if (!DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &ver, sizeof(ver), &ver, sizeof(ver), &br, NULL) || br < sizeof(ver) ||
        !(ver.Flags & AVB_VERSION_FLAG_DEBUG_BUILD)) {
        verdict("INCONCLUSIVE", "INFLIGHT_ARM_OWNER", index, did, "no Debug driver (GET_VERSION): the hold control is not served; not "
                "exercised (never PASS)");
        return;
    }
    hf = open_bound(GENERIC_READ | GENERIC_WRITE, id->net_luid);   /* the separate client: its own open instance */
    if (hf == INVALID_HANDLE_VALUE) {
        verdict("BLOCKED", "INFLIGHT_ARM_OWNER", index, did, "prerequisite: the separate client's open instance was not opened and bound: "
                "no control");
        return;
    }
    printf("\n  --- #352 in-flight case, ownership control (PR #541 review r4757422318): a separate client holds an unused arm while the "
           "case's own setup and cleanup run ---\n");
    st = holdctl(hf, AVB_DEBUG_PHC_HOLD_ARM, AVB_DEBUG_PHC_HOLD_MIN_HOLD_MS, META_RACE_ARM_MS, &fa, &info);
    holdctl_print("separate client ARM", st, info, &fa);
    if (st != 0 || info != sizeof(fa) || fa.state != AVB_DEBUG_PHC_HOLD_ARMED || fa.arm_id == 0) {
        _snprintf_s(reason, sizeof(reason), _TRUNCATE, "prerequisite: the separate client did not establish an unused arm (ntstatus 0x%08lX, "
                    "information %lu): no control", (unsigned long)st, (unsigned long)info);
        verdict("BLOCKED", "INFLIGHT_ARM_OWNER", index, did, reason);
        CloseHandle(hf);
        return;
    }
    ZeroMemory(&ctl, sizeof(ctl));
    ctl.arm_st = (LONG)AVB_NTSTATUS_UNAVAILABLE;
    succret_inflight(h, index, id, sent, &ctl);   /* the case's actual setup and cleanup */
    stq = holdctl(hf, AVB_DEBUG_PHC_HOLD_QUERY, 0, 0, &q, &qinfo);
    holdctl_print("separate client QUERY after the case's setup and cleanup", stq, qinfo, &q);
    kept = stq == 0 && q.arm_id == fa.arm_id && q.state == AVB_DEBUG_PHC_HOLD_ARMED && q.armed_seq == fa.armed_seq && q.hold_begin_seq == 0;
    ZeroMemory(&rel, sizeof(rel));
    if (stq == 0 && q.arm_id == fa.arm_id && q.state == AVB_DEBUG_PHC_HOLD_ARMED) {
        str = holdctl(hf, AVB_DEBUG_PHC_HOLD_DISARM, 0, 0, &rel, &rinfo);   /* released by its owner */
        holdctl_print("separate client DISARM (its owner)", str, rinfo, &rel);
        released = str == 0 && rel.arm_id == fa.arm_id && rel.state == AVB_DEBUG_PHC_HOLD_IDLE;
    }
    CloseHandle(hf);
    _snprintf_s(reason, sizeof(reason), _TRUNCATE, "separate client's arm %llu (armed marker %llu); the case's ARM %s: ntstatus 0x%08lX "
                "information %lu, anything sent %d; afterwards: query ntstatus 0x%08lX, state %u, arm %llu, armed marker %llu, hold begin "
                "%llu; released by its owner %d", fa.arm_id, fa.armed_seq, ctl.arm_sent ? "sent" : "not reached", (unsigned long)ctl.arm_st,
                (unsigned long)ctl.arm_info, ctl.anything_sent, (unsigned long)stq, q.state, q.arm_id, q.armed_seq, q.hold_begin_seq, released);
    if (!ctl.arm_sent) {
        strncat_s(reason, sizeof(reason), ": the case's setup did not reach its ARM (see its evidence lines)", _TRUNCATE);
        verdict("BLOCKED", "INFLIGHT_ARM_OWNER", index, did, reason);
    } else if (ctl.anything_sent) {
        strncat_s(reason, sizeof(reason), ": the case started operations without owning the hold control", _TRUNCATE);
        verdict("FAIL", "INFLIGHT_ARM_OWNER", index, did, reason);
    } else if (ctl.arm_st != (LONG)STATUS_DEVICE_BUSY) {
        strncat_s(reason, sizeof(reason), ": the case's ARM was not refused STATUS_DEVICE_BUSY, so it did not meet the separate client's arm",
                  _TRUNCATE);
        verdict("INCONCLUSIVE", "INFLIGHT_ARM_OWNER", index, did, reason);
    } else if (stq != 0 || q.state == AVB_DEBUG_PHC_HOLD_EXPIRED) {
        strncat_s(reason, sizeof(reason), ": the separate client's arm is not measured unchanged (query failed or the arm expired)", _TRUNCATE);
        verdict("INCONCLUSIVE", "INFLIGHT_ARM_OWNER", index, did, reason);
    } else if (!kept) {
        strncat_s(reason, sizeof(reason), ": the case's setup or cleanup changed another client's unused arm", _TRUNCATE);
        verdict("FAIL", "INFLIGHT_ARM_OWNER", index, did, reason);
    } else {
        strncat_s(reason, sizeof(reason), ": refused, nothing sent, the separate client's arm unchanged", _TRUNCATE);
        verdict("PASS", "INFLIGHT_ARM_OWNER", index, did, reason);
    }
#endif
}

/* #460 TC-TASAPI-020 (--success-retrieval): a real successful ACTIVATE on the originating open instance h and the lookup of its record.
 * The lookups are fr_judge_lookups' (#379), the expectation is the success record of the #352 decision of 2026-11-26; BRACKET and
 * ATTRIBUTED are this case's own. h2 is closed there, h by the caller's owned cleanup */
static void run_succret(HANDLE h, HANDLE h2, UINT32 index, const AVB_ADAPTER_IDENTITY_REQUEST *id, const QUERY_READ *qbefore,
                        long long base, avb_u32 frame)
{
    AVB_TAS_OP_REQUEST op, sent;
    QUERY_READ qa;
    TAS_LK_EXPECT x;
    TAS_LK_OUT o;
    DWORD information = 0;
    LONG st;
    long long t0 = 0, t1 = 0;
    BOOL captured, t0_ok, t1_ok, executed, found;
    TAS_HOLD_CALL oc;
    TAS_HOLD_OUT_EXPECT out;
    TAS_ONE_COMMIT_CLASS k;
    char reason[900], status_text[96];

    build_op(&op, id->net_luid, &qbefore->q, base, frame);
    op.flags = AVB_TAS_F_ACCEPT_UNVERIFIED;   /* #362/#365 R4: authorizes execution of the unqualified HOLD, never HARDWARE_VERIFIED */
    sent = op;
    printf("\n  --- #460: IOCTL_AVB_TAS_ACTIVATE_80C on the originating open instance, HOLD, a valid request that must commit ---\n");
    printf("    request: op=0x%016llX pre=HOLD base=%lld cycle=%lld window=%lld..%lld ms frame=%u flags=0x%X debug_fault=0 gen=%llu%s "
           "epoch=%llu%s\n", op.client_op_id, base, CYCLE_NS, WINDOW_START_NS / NS_PER_MS, WINDOW_END_NS / NS_PER_MS, frame, op.flags,
           op.expected_generation, op.expected_generation == 0 ? " (not reported)" : "", op.context_epoch,
           op.context_epoch == 0 ? " (not reported)" : "");
    t0_ok = read_phc(h, &t0);                 /* the test's own PHC reading immediately before the request */
    st = avb_ioctl_ntstatus(h, IOCTL_AVB_TAS_ACTIVATE_80C, &op, sizeof(op), &op, sizeof(op), &information);
    captured = st != AVB_NTSTATUS_UNAVAILABLE;
    query_lookup(h, op.client_op_id, &qa);    /* ORIGIN: the first query after the operation, before any further mutation */
    t1_ok = read_phc(h, &t1);                 /* and the test's own reading after it */
    tas_fv_status_text(captured, st, status_text, sizeof(status_text));
    printf("    operation: %s information=%lu out_flags=0x%X reserved1=0x%X; PHC before %s%lld, after the first query %s%lld\n", status_text,
           information, information == sizeof(op) ? op.out_flags : 0u, information == sizeof(op) ? op.reserved1 : 0u,
           t0_ok ? "" : "(not read) ", t0, t1_ok ? "" : "(not read) ", t1);
    print_query("lookup on the originating instance", &qa);
    print_lookup("on the originating instance", &qa);

    /* COMMIT: the success control (tas_one_commit, PR #537 review). The required bit 0 comes from the valid pre-operation query's tier
     * and the request as sent, never from the reply being judged */
    ZeroMemory(&oc, sizeof(oc));
    oc.captured = captured;
    oc.status = st;
    oc.information = information;
    oc.echoed = memcmp(&op, &sent, FIELD_OFFSET(AVB_TAS_OP_REQUEST, out_flags)) == 0;
    oc.out_flags = op.out_flags;
    oc.reserved1 = op.reserved1;
    out = tas_one_out_expect((sent.flags & AVB_TAS_F_ACCEPT_UNVERIFIED) != 0, query_valid(qbefore), qbefore->q.limits.tier_hold);
    k = tas_one_commit(&oc, (sent.flags & AVB_TAS_F_ACCEPT_UNVERIFIED) != 0, query_valid(qbefore), qbefore->q.limits.tier_hold,
                       qbefore->q.generation, qbefore->q.context_epoch, query_valid(&qa), qa.q.generation, qa.q.context_epoch);
    executed = k == TAS_ONE_COMMIT_PASS;
    sprintf_s(reason, sizeof(reason), "%s; %s information %lu, bytes 0-135 %s, out_flags 0x%X reserved1 0x%X, required bit 0: %s (tier_hold %u, "
              "pre-state query %s); pair (epoch %llu, generation %llu) -> (epoch %llu, generation %llu), query %s", tas_one_commit_name(k),
              status_text, information, oc.echoed ? "as sent" : "changed", op.out_flags, op.reserved1,
              out == TAS_HOLD_OUT_BIT0 ? "set" : out == TAS_HOLD_OUT_ZERO ? "clear" : "not established", qbefore->q.limits.tier_hold,
              query_valid(qbefore) ? "valid" : "not valid", qbefore->q.context_epoch, qbefore->q.generation,
              query_valid(&qa) ? qa.q.context_epoch : 0ull, query_valid(&qa) ? qa.q.generation : 0ull, query_valid(&qa) ? "valid" : "not valid");
    if (executed) {
        strcat_s(reason, sizeof(reason), ": a real, complete successful operation (COMMITTED); its record is owed (#352)");
        verdict("PASS", "COMMIT", index, id->device_id, reason);
    } else {
        strcat_s(reason, sizeof(reason), ": not a successful-operation control; the lookups are not judged");
        verdict(tas_one_commit_verdict(k) == 1 ? "FAIL" : "INCONCLUSIVE", "COMMIT", index, id->device_id, reason);
    }

    /* #352 decision 2026-11-26, successful accepted-unverified commit: COMMITTED at READBACK, PROGRAMMED, the actual generation + 1, a
     * valid operation-owned bracket; record flags write, mode, commit and both validity bits, plus bit 0 exactly when acceptance acted:
     * the independently established expectation (out), never the reply's own bit (PR #537 review) */
    ZeroMemory(&x, sizeof(x));
    x.client_op_id = sent.client_op_id;
    x.net_luid = id->net_luid;
    x.context_epoch = executed ? qa.q.context_epoch : 0u;
    x.generation_after = executed ? qa.q.generation : 0u;
    x.outcome_known = executed;
    x.result = AVB_TAS_ACT_COMMITTED;
    x.operation = TAS_LK_X_OP_ACTIVATE;
    x.stage = TAS_LK_X_STAGE_READBACK;
    x.hw_effect = TAS_LK_X_EFFECT_PROGRAMMED;
    x.op_flags = TAS_LK_X_FLAG_WRITE_ATTEMPTED | TAS_LK_X_FLAG_MODE_WRITTEN | TAS_LK_X_FLAG_COMMIT_ATTEMPTED |
                 TAS_LK_X_FLAG_PHC_BEFORE_VALID | TAS_LK_X_FLAG_PHC_AFTER_VALID |
                 (out == TAS_HOLD_OUT_BIT0 ? TAS_LK_X_FLAG_UNVERIFIED_ACTIVE : 0u);
    x.ntstatus_known = captured;
    x.ntstatus = st;
    found = executed && tas_lk_reply(TRUE, qa.status, qa.got, &qa.q, id->net_luid, TRUE, TRUE) == TAS_LK_PASS;
    fr_judge_lookups(h, h2, index, id, sent.client_op_id, &qa, executed, &x);

    /* BRACKET: operation-owned, inside the test's own readings around the request */
    if (!found) {
        verdict("BLOCKED", "BRACKET", index, id->device_id, "no record retrieved on the originating open instance (see ORIGIN)");
        verdict("BLOCKED", "ATTRIBUTED", index, id->device_id, "no record retrieved on the originating open instance (see ORIGIN)");
        dupid_blocked(index, id->device_id, "prerequisite: no successful operation with its record retrieved on the originating open "
                      "instance (see COMMIT, ORIGIN): nothing repeated");
        fifo_blocked(0, ARRAYSIZE(g_fifo_lines) - 1, index, id->device_id, "prerequisite: no successful operation with its record "
                     "retrieved on the originating open instance (see COMMIT, ORIGIN): nothing sent");
        verdict("BLOCKED", "INFLIGHT_ARM_OWNER", index, id->device_id, "prerequisite: no successful operation with its record retrieved on the "
                "originating open instance (see COMMIT, ORIGIN): the case is not run, nothing armed");
        inflight_all(NULL, "BLOCKED", index, id->device_id, "prerequisite: no successful operation with its record retrieved on the originating "
                     "open instance (see COMMIT, ORIGIN): the request is not known to be stale, nothing sent");
        return;
    }
    o = tas_lk_bracket_window(&qa.q.lookup, t0_ok && t1_ok, (avb_u64)t0, (avb_u64)t1);
    sprintf_s(reason, sizeof(reason), "record bracket [%llu, %llu] op_flags 0x%X; the test's readings before the request %lld%s and after "
              "the first query %lld%s", qa.q.lookup.phc_before_commit_ns, qa.q.lookup.phc_after_commit_ns, qa.q.lookup.op_flags, t0,
              t0_ok ? "" : " (not read)", t1, t1_ok ? "" : " (not read)");
    verdict(o == TAS_LK_PASS ? "PASS" : o == TAS_LK_FAIL ? "FAIL" : "INCONCLUSIVE", "BRACKET", index, id->device_id, reason);

    /* ATTRIBUTED: the query's retained commit, compared only when it is this exact operation's */
    o = tas_lk_attributed(&qa.q.lookup, query_valid(&qa), &qa.q, qbefore->q.context_epoch, qbefore->q.generation + 1);
    sprintf_s(reason, sizeof(reason), "first query after the operation: epoch %llu generation %llu (the operation's %llu, %llu) current_commit "
              "state %u bracket [%llu, %llu]; record bracket [%llu, %llu]%s", qa.q.context_epoch, qa.q.generation, qbefore->q.context_epoch,
              qbefore->q.generation + 1, qa.q.current_commit.state, qa.q.current_commit.phc_before_commit_ns,
              qa.q.current_commit.phc_after_commit_ns, qa.q.lookup.phc_before_commit_ns, qa.q.lookup.phc_after_commit_ns,
              o == TAS_LK_INCONCLUSIVE ? ": attribution to this operation not established, nothing compared" : "");
    verdict(o == TAS_LK_PASS ? "PASS" : o == TAS_LK_FAIL ? "FAIL" : "INCONCLUSIVE", "ATTRIBUTED", index, id->device_id, reason);

    /* DUPID_*: the retained id repeated (#352 store decision item 3), after the success lines and before the owned cleanup */
    succret_dupid(h, index, id, &sent, &qa);

    /* FIFO_*: the eight-record FIFO and the reuse of an evicted id (#352 store decision, capacity and lifetime) */
    succret_fifo(h, index, id, &sent, &qa);

    /* INFLIGHT_*: a duplicate of a request still in flight (#352 store decision item 3, active reservation), on a new instance */
    succret_inflight_owner(h, index, id, &sent);   /* INFLIGHT_ARM_OWNER: the case's setup and cleanup against a separate client's arm */
    succret_inflight(h, index, id, &sent, NULL);
}

static void reset_case_state(const TAS_ACT_CASE *c)
{
    g_mode = c->mode;
    g_case = c->case_id;
    g_fault_case = 0;
    g_fr_case = 0;
    g_meta_case = 0;
    g_failed = g_blocked = g_ran = 0;
    g_tas_adapters = 0;
    g_capture_luid = 0;
    g_next_seq = 0;
    memset(g_send_us, 0, sizeof(g_send_us));
    g_last_send_error = 0;
    g_all = NULL;
    g_nall = 0;
    g_cleanup_link_was_up = TRUE;
    InterlockedExchange(&g_pending_adapter, -1);
    InterlockedExchange(&g_pending_did, 0);
    InterlockedExchange(&g_pending_setup, 0);
}

/* One case: its own Winsock use, device handle and adapter discovery (a NIC cycle of an earlier case may have reordered the
 * enumeration). Returns tas_act_case_exit of its own counts */
static int run_case(void)
{
    AVB_ADAPTER_IDENTITY_REQUEST *ids = NULL, *all = NULL, first;
    BOOL complete = FALSE;
    IOCTL_VERSION version = {0};
    WSADATA wsa;
    DWORD br = 0;
    HANDLE h;
    UINT32 i = 0, count = 0, stored = 0, nall = 0;

    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        printf("[BLOCKED] %s: Winsock unavailable\n", g_case);
        return 3;
    }
    h = open_device(GENERIC_READ | GENERIC_WRITE);
    if (h == INVALID_HANDLE_VALUE) {
        printf("[BLOCKED] %s: cannot open %s (error %lu)\n", g_case, DEVICE_NAME, GetLastError());
        WSACleanup();
        return 3;
    }
    if (DeviceIoControl(h, IOCTL_AVB_GET_VERSION, &version, sizeof(version), &version, sizeof(version), &br, NULL)) {
        printf("    [EVIDENCE] driver version %u.%u flags=0x%04X (%s build)\n", version.Major, version.Minor, version.Flags,
               (version.Flags & AVB_VERSION_FLAG_DEBUG_BUILD) ? "Debug" : "Release");
    }
    driver_provenance();

    /* Identities first (a NIC cycle may reorder the enumeration), every one of them: the arrays are sized by the driver's count,
     * no fixed inventory; an incomplete inventory is a nonpassing setup result, never silence. No observer is chosen by model */
    if (identity_at(h, 0, &first)) {
        count = first.count;
        ids = (AVB_ADAPTER_IDENTITY_REQUEST *)calloc(count, sizeof(*ids));
        all = (AVB_ADAPTER_IDENTITY_REQUEST *)calloc(count, sizeof(*all));
        complete = ids != NULL && all != NULL;
        for (i = 0; complete && i < count; i++) {
            AVB_ADAPTER_IDENTITY_REQUEST id;
            if (!identity_at(h, i, &id) || id.count != count) {
                complete = FALSE;
                break;
            }
            all[nall++] = id;
            if (g_mode == MODE_HOLDCTL) {
                /* #505: the PHC hold applies to every adapter with a PHC; the ACTIVATE line inside checks TSN_TAS itself */
            } else if (id.capabilities & INTEL_CAP_TSN_TAS) {
                ids[stored++] = id;
            } else {
                printf("[SKIP_UNSUPPORTED] %s-COMMIT/adapter:%u did=0x%04X: adapter does not advertise INTEL_CAP_TSN_TAS\n", g_case, i, id.device_id);
            }
        }
    }
    CloseHandle(h);
    if (!complete) {
        printf("[BLOCKED] %s-DISCOVERY: adapter discovery incomplete: %u of %u identities validated; untested adapters are not passes\n",
               g_case, i, count);
        g_blocked++;
    }
    g_all = all;
    g_nall = nall;
    if (g_mode == MODE_HOLDCTL) {
        for (i = 0; i < nall; i++) {   /* #505: every enumerated adapter that advertises a PHC, no fixed limit */
            if (all[i].capabilities & INTEL_CAP_BASIC_1588) {
                run_holdctl_adapter(all[i].index, &all[i]);
            } else {
                printf("[SKIP_UNSUPPORTED] %s/adapter:%u did=0x%04X: adapter does not advertise INTEL_CAP_BASIC_1588\n", g_case, all[i].index,
                       all[i].device_id);
            }
        }
    }
    for (i = 0; i < stored; i++) {   /* every TAS adapter, no fixed limit */
        g_tas_adapters++;
        if (g_mode == MODE_FAULTV) {
            /* #482: F1 then F2, each a complete run with its own handles, pre-state, observer and owned cleanup */
            g_fault_case = 1;
            g_case = "TC-TASACT-FAULT-001-F1";
            run_adapter(ids[i].index, &ids[i]);
            g_fault_case = 2;
            g_case = "TC-TASACT-FAULT-001-F2";
            run_adapter(ids[i].index, &ids[i]);
            g_case = "TC-TASACT-FAULT-001";
        } else if (g_mode == MODE_FAILRET) {
            /* #379: the injected failure (the RED of dbbe3bd), then the Release-legal stale generation, each a complete run */
            g_fr_case = 1;
            g_case = "TC-TASAPI-014";
            run_adapter(ids[i].index, &ids[i]);
            g_fr_case = 2;
            g_case = "TC-TASAPI-014-STALE";
            run_adapter(ids[i].index, &ids[i]);
            g_case = "TC-TASAPI-014";
        } else if (g_mode == MODE_META) {
            /* #357: the sequential events, the F1 interleaving twice and the FilterRestart, each a complete run with its own pre-state and cleanup */
            g_meta_case = 1;
            run_adapter(ids[i].index, &ids[i]);
            g_meta_case = 2;
            g_case = "TC-TASACT-META-002";
            run_adapter(ids[i].index, &ids[i]);
            g_meta_case = 3;
            g_case = "TC-TASACT-META-003";
            run_adapter(ids[i].index, &ids[i]);
            g_meta_case = 4;
            g_case = "TC-TASACT-META-004";
            run_adapter(ids[i].index, &ids[i]);
            g_meta_case = 5;
            g_case = "TC-TASACT-META-005";
            run_adapter(ids[i].index, &ids[i]);
            g_meta_case = 6;
            g_case = "TC-TASACT-META-006";
            run_adapter(ids[i].index, &ids[i]);
            g_meta_case = 7;
            g_case = "TC-TASACT-META-007";
            run_adapter(ids[i].index, &ids[i]);
            g_case = "TC-TASACT-META-001";
        } else {
            run_adapter(ids[i].index, &ids[i]);
        }
    }
    g_all = NULL;
    g_nall = 0;
    free(ids);
    free(all);
    WSACleanup();

    printf("\nTAS adapters run=%d case executions=%d nonpassing verdicts=%d blocked=%d\n", g_tas_adapters, g_ran, g_failed, g_blocked);
    return tas_act_case_exit(g_ran, g_failed, g_blocked);
}

int main(int argc, char **argv)
{
    static const char *const outcome[] = { "PASSED", "FAILED", "NO APPLICABLE ADAPTER", "BLOCKED" };
    unsigned k;
    int rc;

    setvbuf(stdout, NULL, _IONBF, 0);
    SetConsoleCtrlHandler(on_console_ctrl, TRUE);
    SetUnhandledExceptionFilter(on_crash);
    printf("=== IntelAvbFilter - IOCTL_AVB_TAS_ACTIVATE on real hardware (#357) ===\n");
    if (!tas_act_select(argc, argv, g_selected)) {
        printf("[BLOCKED] test_tas_activate: unknown argument; without arguments every case runs, or select with:");
        for (k = 0; k < TAS_ACT_CASE_COUNT; k++) {
            printf(" %s", g_tas_act_cases[k].arg);
        }
        printf("\n");
        return 3;
    }
    for (k = 0; k < TAS_ACT_CASE_COUNT; k++) {
        if (g_selected[k]) {
            printf("\n--- case %s (%s) ---\n", g_tas_act_cases[k].arg, g_tas_act_cases[k].case_id);
            reset_case_state(&g_tas_act_cases[k]);
            InterlockedExchange(&g_case_pos, (LONG)k);
            g_case_result[k] = run_case();
            if (report_pending()) {
                g_case_result[k] = 1;   /* the case ended without reporting the restoration it owns: never successful */
            }
            InterlockedExchange(&g_case_pos, -1);
        }
    }
    rc = tas_act_run_exit(g_selected, g_case_result);
    printf("\n--- result per case ---\n");
    for (k = 0; k < TAS_ACT_CASE_COUNT; k++) {
        if (g_selected[k]) {
            printf("  %-18s %s: %s (%d)\n", g_tas_act_cases[k].arg, g_tas_act_cases[k].case_id,
                   g_case_result[k] >= 0 && g_case_result[k] <= 3 ? outcome[g_case_result[k]] : "FAILED", g_case_result[k]);
        } else {
            printf("  %-18s %s: not selected\n", g_tas_act_cases[k].arg, g_tas_act_cases[k].case_id);
        }
    }
    printf("run exit status %d (0 only when every selected case passed)\n", rc);
    return rc;
}
