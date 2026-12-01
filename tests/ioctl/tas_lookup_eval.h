/* tas_lookup_eval.h - one #352 operation-record lookup through IOCTL_AVB_TAS_QUERY_HW, and the record it returns (TC-TASAPI-014, #379).
 * Pure: no I/O.
 *
 * Used by tests/hardware/test_tas_activate.c (--failure-retrieval) and tests/ioctl/test_ioctl_dev_lifecycle.c (--init-retry-fault,
 * TC-TASAPI-014-NOT-READY), and checked offline by tests/unit/test_tas_restore_contract.c (TC-MOCK-081). The offline check is test
 * logic only, never a lookup on hardware.
 *
 * Published rules:
 *   - #365 12.1: the query's inputs are version, size and lookup_client_op_id. A bound adapter without INTEL_CAP_TSN_TAS is refused
 *     STATUS_NOT_SUPPORTED, a family without a query register map STATUS_NOT_IMPLEMENTED; both before any lookup;
 *   - #365 12.2: lookup_result NOT_REQUESTED 1 (id 0 only), FOUND 2, NOT_FOUND 3 (a store exists and holds no such record),
 *     NOT_IMPLEMENTED 4 (no store, nothing searched); lookup is valid only with FOUND and otherwise all 0 (U1);
 *   - #352 AC1/AC2 and its 2026-11-17 terminology: a failed operation's record is found on its originating open instance; a handle
 *     duplicated from that instance is the same instance; an independent CreateFile instance or another adapter gets NOT_FOUND;
 *   - #352 R1 L7: an operation that attempted a register write advances the generation exactly once, so its generation_after is the
 *     generation it was admitted with + 1;
 *   - #365 13.4: FAILED_RESTORED 3 completes STATUS_IO_DEVICE_ERROR, STATE_CONFLICT 12 STATUS_INVALID_DEVICE_STATE;
 *   - #352 store decision 2026-11-26 (comment 7197749021) and the #365 supplement (7197761605): operation, stage, hw_effect and
 *     op_flags encodings; the operation's actual epoch/generation (0 = not observed), never the request's pair; each bracket field
 *     valid only with its op_flags bit, otherwise 0; op_flags bit 0 only for COMMITTED with explicit acceptance acted.
 */
#ifndef TAS_LOOKUP_EVAL_H
#define TAS_LOOKUP_EVAL_H

#include <windows.h>
#include <string.h>
#include "../../include/avb_ioctl.h"
#include "../common/avb_verdict.h"   /* the SDK NTSTATUS values, AVB_NTSTATUS_UNAVAILABLE */

typedef enum {
    TAS_LK_PASS = 0,          /* the answer this instance must get */
    TAS_LK_FAIL,              /* an observed wrong answer */
    TAS_LK_NOT_IMPLEMENTED,   /* the query (STATUS_NOT_IMPLEMENTED) or the store (lookup_result NOT_IMPLEMENTED) is missing:
                                 SKIP_NOT_IMPLEMENTED, nonpassing */
    TAS_LK_UNSUPPORTED,       /* another adapter without INTEL_CAP_TSN_TAS refused the query: no lookup happened there, so isolation
                                 is not exercised on it (SKIP_UNSUPPORTED, named as not exercised) */
    TAS_LK_INCONCLUSIVE       /* the measurement failed, or the reply does not show the instance's binding */
} TAS_LK_OUT;

/** The lookup bytes are all 0 */
static __inline BOOL tas_lk_record_zero(const AVB_TAS_OP_RECORD *r)
{
    const unsigned char *p = (const unsigned char *)r;
    size_t i;

    for (i = 0; i < sizeof(*r); i++) {
        if (p[i] != 0) {
            return FALSE;
        }
    }
    return TRUE;
}

/** One lookup reply on one open instance.
 *  captured     the raw NTSTATUS was captured
 *  status, got  the raw NTSTATUS and IoStatus.Information
 *  q            the reply; read only with STATUS_SUCCESS
 *  luid         the adapter the instance was bound to
 *  tas          that adapter advertises INTEL_CAP_TSN_TAS
 *  originating  the instance is the operation's originating open instance, or a handle duplicated from it */
static __inline TAS_LK_OUT tas_lk_reply(BOOL captured, LONG status, DWORD got, const AVB_TAS_QUERY_HW_REQUEST *q, avb_u64 luid, BOOL tas,
                                        BOOL originating)
{
    if (!captured || status == (LONG)AVB_NTSTATUS_UNAVAILABLE) {
        return TAS_LK_INCONCLUSIVE;
    }
    if (status == (LONG)STATUS_NOT_SUPPORTED) {
        /* capability absent: no lookup; capability present (or the operation ran there): advertised, yet refused */
        return (tas || originating) ? TAS_LK_FAIL : TAS_LK_UNSUPPORTED;
    }
    if (status == (LONG)STATUS_NOT_IMPLEMENTED) {
        return TAS_LK_NOT_IMPLEMENTED;
    }
    if (status != (LONG)STATUS_SUCCESS) {
        return TAS_LK_INCONCLUSIVE;   /* the measurement failed; no answer to judge */
    }
    if (got != (DWORD)sizeof(*q) || q->version != AVB_TAS_QUERY_VERSION || q->size != (avb_u32)sizeof(*q)) {
        return TAS_LK_FAIL;           /* a success without the complete reply */
    }
    if (q->net_luid != luid) {
        return TAS_LK_INCONCLUSIVE;   /* the reply is not shown to be this instance's adapter */
    }
    switch (q->lookup_result) {
    case AVB_TAS_LOOKUP_FOUND:
        return originating ? TAS_LK_PASS : TAS_LK_FAIL;
    case AVB_TAS_LOOKUP_NOT_FOUND:
        if (!tas_lk_record_zero(&q->lookup)) {
            return TAS_LK_FAIL;       /* U1: record bytes without FOUND */
        }
        return originating ? TAS_LK_FAIL : TAS_LK_PASS;
    case AVB_TAS_LOOKUP_NOT_IMPLEMENTED:
        return tas_lk_record_zero(&q->lookup) ? TAS_LK_NOT_IMPLEMENTED : TAS_LK_FAIL;
    default:
        return TAS_LK_FAIL;           /* NOT_REQUESTED for a non-zero id, 0 or an undefined value */
    }
}

/* The record encodings accepted on #352 (comment 7197749021, 2026-11-26), transcribed here as the test's own oracle. The driver's SSOT
 * symbols in avb_ioctl.h are cross-checked below once they exist; until then nothing here depends on the implementation */
#define TAS_LK_X_OP_ACTIVATE            1u
#define TAS_LK_X_STAGE_DEVICE           3u   /* capability, operation or readiness */
#define TAS_LK_X_STAGE_METADATA         5u
#define TAS_LK_X_STAGE_SCHEDULE_WRITE  11u
#define TAS_LK_X_STAGE_POST_COMMIT_PHC 14u
#define TAS_LK_X_STAGE_READBACK        15u
#define TAS_LK_X_EFFECT_NONE            1u
#define TAS_LK_X_EFFECT_RESTORED        3u
#define TAS_LK_X_EFFECT_PROGRAMMED      6u
#define TAS_LK_X_FLAG_UNVERIFIED_ACTIVE 0x01u   /* COMMITTED with explicit acceptance acted only */
#define TAS_LK_X_FLAG_WRITE_ATTEMPTED   0x02u
#define TAS_LK_X_FLAG_MODE_WRITTEN      0x04u
#define TAS_LK_X_FLAG_COMMIT_ATTEMPTED  0x08u
#define TAS_LK_X_FLAG_PHC_BEFORE_VALID  0x10u
#define TAS_LK_X_FLAG_PHC_AFTER_VALID   0x20u
#ifdef AVB_TAS_REC_STAGE_SCHEDULE_WRITE   /* the implementation's SSOT symbols, when declared, must carry the published values */
C_ASSERT(AVB_TAS_REC_OP_ACTIVATE == TAS_LK_X_OP_ACTIVATE);
C_ASSERT(AVB_TAS_REC_STAGE_DEVICE == TAS_LK_X_STAGE_DEVICE);
C_ASSERT(AVB_TAS_REC_STAGE_METADATA == TAS_LK_X_STAGE_METADATA);
C_ASSERT(AVB_TAS_REC_STAGE_SCHEDULE_WRITE == TAS_LK_X_STAGE_SCHEDULE_WRITE);
C_ASSERT(AVB_TAS_REC_STAGE_POST_COMMIT_PHC == TAS_LK_X_STAGE_POST_COMMIT_PHC);
C_ASSERT(AVB_TAS_REC_STAGE_READBACK == TAS_LK_X_STAGE_READBACK);
C_ASSERT(AVB_TAS_REC_EFFECT_NONE == TAS_LK_X_EFFECT_NONE);
C_ASSERT(AVB_TAS_REC_EFFECT_RESTORED == TAS_LK_X_EFFECT_RESTORED);
C_ASSERT(AVB_TAS_REC_EFFECT_PROGRAMMED == TAS_LK_X_EFFECT_PROGRAMMED);
C_ASSERT(AVB_TAS_REC_FLAG_UNVERIFIED_CONFIG_ACTIVE == TAS_LK_X_FLAG_UNVERIFIED_ACTIVE);
C_ASSERT(AVB_TAS_REC_FLAG_WRITE_ATTEMPTED == TAS_LK_X_FLAG_WRITE_ATTEMPTED);
C_ASSERT(AVB_TAS_REC_FLAG_MODE_WRITTEN == TAS_LK_X_FLAG_MODE_WRITTEN);
C_ASSERT(AVB_TAS_REC_FLAG_COMMIT_ATTEMPTED == TAS_LK_X_FLAG_COMMIT_ATTEMPTED);
C_ASSERT(AVB_TAS_REC_FLAG_PHC_BEFORE_COMMIT_VALID == TAS_LK_X_FLAG_PHC_BEFORE_VALID);
C_ASSERT(AVB_TAS_REC_FLAG_PHC_AFTER_COMMIT_VALID == TAS_LK_X_FLAG_PHC_AFTER_VALID);
#endif

/* Record fields compared with what the test sent and observed */
#define TAS_LK_F_ID        0x001u   /* client_op_id */
#define TAS_LK_F_LUID      0x002u   /* net_luid */
#define TAS_LK_F_EPOCH     0x004u   /* context_epoch: the actual one */
#define TAS_LK_F_GEN       0x008u   /* generation_after: the actual one */
#define TAS_LK_F_RESULT    0x010u   /* result */
#define TAS_LK_F_NTSTATUS  0x020u   /* ntstatus */
#define TAS_LK_F_OPERATION 0x040u   /* operation */
#define TAS_LK_F_STAGE     0x080u   /* stage */
#define TAS_LK_F_EFFECT    0x100u   /* hw_effect */
#define TAS_LK_F_FLAGS     0x200u   /* op_flags */
#define TAS_LK_F_BRACKET   0x400u   /* phc_before/after_commit_ns against their validity bits */
#define TAS_LK_IDENTITY    0x03Fu   /* the CONTENT line: identity, actual metadata, result, completion */
#define TAS_LK_FIELDS      0x7C0u   /* the STAGE line: operation, stage, effect, flags, bracket */

/* What the record of one operation must contain, from the request and the test's independent observations. A field whose expected
 * value is not established is not compared (counted unmeasured), never assumed */
typedef struct {
    avb_u64 client_op_id, net_luid;   /* as sent */
    avb_u64 context_epoch;            /* the actual epoch the test proved around the operation; 0 = not established */
    avb_u64 generation_after;         /* the actual generation the test proved after it; 0 = not established */
    BOOL outcome_known;               /* result, operation, stage, hw_effect and op_flags established by observation */
    avb_u32 result, operation, stage, hw_effect, op_flags;
    BOOL ntstatus_known;              /* the completion's raw NTSTATUS was captured */
    LONG ntstatus;
} TAS_LK_EXPECT;

typedef struct {
    unsigned mismatch;     /* TAS_LK_F_*: compared and different */
    unsigned unmeasured;   /* TAS_LK_F_*: the expected value is not established, so the field is not compared */
} TAS_LK_CONTENT;

/** The record found for the operation against its expectation. The bracket (#352: each field valid only with its bit, otherwise 0)
 *  is judged against the record's own validity bits: a value without its bit is fabricated timing, and two valid values must be
 *  ordered. Which bits must be set is part of the expected op_flags */
static __inline TAS_LK_CONTENT tas_lk_content(const AVB_TAS_OP_RECORD *r, const TAS_LK_EXPECT *x)
{
    TAS_LK_CONTENT c = { 0u, 0u };
    const BOOL bv = (r->op_flags & TAS_LK_X_FLAG_PHC_BEFORE_VALID) != 0;
    const BOOL av = (r->op_flags & TAS_LK_X_FLAG_PHC_AFTER_VALID) != 0;

    if (r->client_op_id != x->client_op_id) { c.mismatch |= TAS_LK_F_ID; }
    if (r->net_luid != x->net_luid) { c.mismatch |= TAS_LK_F_LUID; }
    if (x->context_epoch == 0) { c.unmeasured |= TAS_LK_F_EPOCH; }
    else if (r->context_epoch != x->context_epoch) { c.mismatch |= TAS_LK_F_EPOCH; }
    if (x->generation_after == 0) { c.unmeasured |= TAS_LK_F_GEN; }
    else if (r->generation_after != x->generation_after) { c.mismatch |= TAS_LK_F_GEN; }
    if (!x->ntstatus_known || x->ntstatus == (LONG)AVB_NTSTATUS_UNAVAILABLE) { c.unmeasured |= TAS_LK_F_NTSTATUS; }
    else if ((LONG)r->ntstatus != x->ntstatus) { c.mismatch |= TAS_LK_F_NTSTATUS; }
    if (!x->outcome_known) {
        c.unmeasured |= TAS_LK_F_RESULT | TAS_LK_F_OPERATION | TAS_LK_F_STAGE | TAS_LK_F_EFFECT | TAS_LK_F_FLAGS;
    } else {
        if (r->result != x->result) { c.mismatch |= TAS_LK_F_RESULT; }
        if (r->operation != x->operation) { c.mismatch |= TAS_LK_F_OPERATION; }
        if (r->stage != x->stage) { c.mismatch |= TAS_LK_F_STAGE; }
        if (r->hw_effect != x->hw_effect) { c.mismatch |= TAS_LK_F_EFFECT; }
        if (r->op_flags != x->op_flags) { c.mismatch |= TAS_LK_F_FLAGS; }
    }
    if ((!bv && r->phc_before_commit_ns != 0) || (!av && r->phc_after_commit_ns != 0) ||
        (bv && av && r->phc_before_commit_ns > r->phc_after_commit_ns)) {
        c.mismatch |= TAS_LK_F_BRACKET;
    }
    return c;
}

/** One line's verdict over the fields in mask: a compared difference is FAIL, whatever else is missing; otherwise a missing expected
 *  value is INCONCLUSIVE */
static __inline TAS_LK_OUT tas_lk_content_out(TAS_LK_CONTENT c, unsigned mask)
{
    if ((c.mismatch & mask) != 0) {
        return TAS_LK_FAIL;
    }
    return (c.unmeasured & mask) != 0 ? TAS_LK_INCONCLUSIVE : TAS_LK_PASS;
}

/* #460 (TC-TASAPI-020): the success record's operation-owned commit bracket, and the comparison with the query's retained commit only
 * under attribution (#352 decision 2026-11-26: "comparing against a later adapter query requires attribution to this operation") */

/** BRACKET of a COMMITTED record: both validity bits set, the pair ordered, and inside the test's own PHC readings taken immediately
 *  before the request (t0) and after its first query (t1). Missing bits or a reversed pair is FAIL; without both test readings, or
 *  with t1 below t0 (a PHC step between them), the window is not established: INCONCLUSIVE */
static __inline TAS_LK_OUT tas_lk_bracket_window(const AVB_TAS_OP_RECORD *r, BOOL t_known, avb_u64 t0, avb_u64 t1)
{
    const avb_u32 both = TAS_LK_X_FLAG_PHC_BEFORE_VALID | TAS_LK_X_FLAG_PHC_AFTER_VALID;

    if ((r->op_flags & both) != both || r->phc_before_commit_ns > r->phc_after_commit_ns) {
        return TAS_LK_FAIL;
    }
    if (!t_known || t0 > t1) {
        return TAS_LK_INCONCLUSIVE;
    }
    return (t0 <= r->phc_before_commit_ns && r->phc_after_commit_ns <= t1) ? TAS_LK_PASS : TAS_LK_FAIL;
}

/** ATTRIBUTED: the query's retained commit is this operation's only when the reply is valid, in the epoch the test proved, at exactly
 *  the generation the test proved after the operation (every later write-attempted mutation or invalidating event would have advanced
 *  it, #352 R1 L7/L9/L10) and with current_commit RETAINED. Only then must its bracket equal the record's; otherwise nothing is
 *  compared (INCONCLUSIVE) */
static __inline TAS_LK_OUT tas_lk_attributed(const AVB_TAS_OP_RECORD *r, BOOL qvalid, const AVB_TAS_QUERY_HW_REQUEST *q,
                                             avb_u64 epoch, avb_u64 generation)
{
    if (!qvalid || epoch == 0 || generation == 0 || q->context_epoch != epoch || q->generation != generation ||
        q->current_commit.state != AVB_TAS_COMMIT_RETAINED) {
        return TAS_LK_INCONCLUSIVE;
    }
    return (q->current_commit.phc_before_commit_ns == r->phc_before_commit_ns &&
            q->current_commit.phc_after_commit_ns == r->phc_after_commit_ns) ? TAS_LK_PASS : TAS_LK_FAIL;
}

#endif /* TAS_LOOKUP_EVAL_H */
