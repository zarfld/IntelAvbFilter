/*
 * avb_test_report.h - shared test reporting for native tests (header-only)
 *
 * Design: 04-design/components/DES-C-TEST-011-ci-hil-reporting-lifecycle-cleanup-gate.md, section 6 (#578, #580)
 * Same records as tools/lib/AvbTestReport.ps1: one JSON object per line in the file named by AVB_TEST_JOURNAL
 * (schema avb-test-record/1), flushed after each record. Without that variable the test only prints its console lines.
 *
 *   AVB_REPORT r;
 *   AvbReportBegin(&r, "test_name");
 *   AvbReportInit(&r, AVB_REPORT_SUCCESS, NULL);
 *   AvbReportCaseBegin(&r, "TC-X-001", &adapter);              adapter NULL: the case has no adapter; see AVB_REPORT_ADAPTER
 *   AvbReportAssert(&r, value == 5, "value", "5", text);
 *   AvbReportCaseEnd(&r, AVB_VERDICT_PASS, status, NULL);      AVB_NTSTATUS_UNAVAILABLE: no status observed
 *   AvbReportCleanup(&r, AVB_REPORT_SUCCESS, AVB_REPORT_REQUIRED_YES, NULL);
 *   return AvbReportEnd(&r);                                   exit code from the case verdicts only
 *
 * One AVB_REPORT belongs to one thread. Strings are UTF-8; NULL is written as null.
 *
 * Verified by tests/unit/ci/test_report_conformance.ps1 (TEST-TEST-REPORT-001, #588), which compiles a producer with it.
 */
#pragma once

#include <stdlib.h>
#include <string.h>
#include "avb_verdict.h"

typedef enum { AVB_REPORT_SUCCESS = 0, AVB_REPORT_FAILED, AVB_REPORT_NOT_VERIFIED, AVB_REPORT_NOT_REQUIRED } AVB_REPORT_OUTCOME;
typedef enum { AVB_REPORT_REQUIRED_YES = 0, AVB_REPORT_REQUIRED_NO, AVB_REPORT_REQUIRED_UNKNOWN } AVB_REPORT_REQUIRED;

/* What IOCTL_AVB_GET_ADAPTER_IDENTITY returned for the adapter. NET_LUID keeps two adapters of one model apart; 0 means
 * the test did not read it, and the case is reported with identity UNRESOLVED. The index is for display only. */
typedef struct {
    int                index;          /* enumeration index, shown as /adapter:N */
    unsigned           vendor_id;
    unsigned           device_id;
    unsigned           capabilities;   /* INTEL_CAP_* */
    unsigned long long net_luid;
} AVB_REPORT_ADAPTER;

typedef struct {
    char  *text;
    size_t len, cap;
    int    failed;       /* out of memory: the record is not written */
} AVB_REPORT_BUFFER;

typedef struct {
    HANDLE              journal;
    int                 want_journal, write_failed;
    unsigned            seq;
    const char         *program;
    int                 pass, fail, open_result;      /* open_result: BLOCKED or INCONCLUSIVE seen */
    const char         *tc;                           /* current case */
    AVB_REPORT_ADAPTER  adapter;
    int                 has_adapter, repeat;
    char              **seen;                         /* one entry per started case, to number repeats */
    size_t              seen_count;
} AVB_REPORT;

static __inline void avb_report_raw(AVB_REPORT_BUFFER *b, const char *s, size_t n)
{
    if (b->failed) return;
    if (b->len + n + 1 > b->cap) {
        size_t cap = (b->len + n + 1) * 2;
        char *t = (char *)realloc(b->text, cap);
        if (!t) { b->failed = 1; return; }
        b->text = t; b->cap = cap;
    }
    memcpy(b->text + b->len, s, n);
    b->len += n;
    b->text[b->len] = 0;
}

static __inline void avb_report_str(AVB_REPORT_BUFFER *b, const char *s)
{
    char u[8];
    if (!s) { avb_report_raw(b, "null", 4); return; }
    avb_report_raw(b, "\"", 1);
    for (; *s; s++) {
        unsigned char c = (unsigned char)*s;
        if (c == '"' || c == '\\') { u[0] = '\\'; u[1] = (char)c; avb_report_raw(b, u, 2); }
        else if (c < 0x20) { _snprintf_s(u, sizeof(u), _TRUNCATE, "\\u%04x", c); avb_report_raw(b, u, 6); }
        else avb_report_raw(b, s, 1);
    }
    avb_report_raw(b, "\"", 1);
}

static __inline void avb_report_field(AVB_REPORT_BUFFER *b, const char *name, const char *value)
{
    avb_report_raw(b, ",", 1); avb_report_str(b, name); avb_report_raw(b, ":", 1); avb_report_str(b, value);
}

/* value is a number, true, false or null */
static __inline void avb_report_plain(AVB_REPORT_BUFFER *b, const char *name, const char *value)
{
    avb_report_raw(b, ",", 1); avb_report_str(b, name); avb_report_raw(b, ":", 1); avb_report_raw(b, value, strlen(value));
}

static __inline void avb_report_int(AVB_REPORT_BUFFER *b, const char *name, int value)
{
    char n[16];
    _snprintf_s(n, sizeof(n), _TRUNCATE, "%d", value);
    avb_report_plain(b, name, n);
}

static __inline void avb_report_open(AVB_REPORT *r, AVB_REPORT_BUFFER *b, const char *kind)
{
    char head[192];
    SYSTEMTIME t;
    memset(b, 0, sizeof(*b));
    GetSystemTime(&t);
    r->seq++;
    _snprintf_s(head, sizeof(head), _TRUNCATE,
                "{\"schema\":\"avb-test-record/1\",\"seq\":%u,\"utc\":\"%04u-%02u-%02uT%02u:%02u:%02u.%03uZ\","
                "\"kind\":\"%s\",\"origin\":{\"type\":\"test\",\"pid\":%lu}",
                r->seq, t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, t.wMilliseconds, kind, GetCurrentProcessId());
    avb_report_raw(b, head, strlen(head));
    avb_report_field(b, "program", r->program);
}

static __inline void avb_report_close(AVB_REPORT *r, AVB_REPORT_BUFFER *b)
{
    DWORD done = 0;
    avb_report_raw(b, "}\n", 2);
    if (r->want_journal) {
        int ok = !b->failed && r->journal != INVALID_HANDLE_VALUE &&
                 WriteFile(r->journal, b->text, (DWORD)b->len, &done, NULL) && done == b->len && FlushFileBuffers(r->journal);
        if (!ok && !r->write_failed) {   /* the test runs on; the collector finds the gap in the journal */
            printf("[REPORT:WRITE_FAILED] error %lu\n", GetLastError());
            r->write_failed = 1;
        }
    }
    free(b->text);
}

static __inline void avb_report_case(AVB_REPORT *r, AVB_REPORT_BUFFER *b)
{
    avb_report_field(b, "tc", r->tc);
    if (r->has_adapter) {
        char vid[16], did[16], caps[16], luid[24];
        AVB_REPORT_BUFFER a;
        memset(&a, 0, sizeof(a));
        _snprintf_s(vid, sizeof(vid), _TRUNCATE, "0x%04X", r->adapter.vendor_id);
        _snprintf_s(did, sizeof(did), _TRUNCATE, "0x%04X", r->adapter.device_id);
        _snprintf_s(caps, sizeof(caps), _TRUNCATE, "0x%08X", r->adapter.capabilities);
        _snprintf_s(luid, sizeof(luid), _TRUNCATE, "0x%016llX", r->adapter.net_luid);
        avb_report_int(&a, "index", r->adapter.index);
        avb_report_field(&a, "vid", vid);
        avb_report_field(&a, "did", did);
        avb_report_field(&a, "caps", caps);
        avb_report_field(&a, "luid", r->adapter.net_luid ? luid : NULL);
        avb_report_raw(b, ",\"adapter\":{", 12);
        if (a.failed) b->failed = 1; else avb_report_raw(b, a.text + 1, a.len - 1);   /* without the leading comma */
        avb_report_raw(b, "}", 1);
        free(a.text);
    } else {
        avb_report_plain(b, "adapter", "null");
    }
    avb_report_int(b, "repeat", r->repeat);
}

static __inline void AvbReportBegin(AVB_REPORT *r, const char *program)
{
    wchar_t *path;
    DWORD n = GetEnvironmentVariableW(L"AVB_TEST_JOURNAL", NULL, 0);
    memset(r, 0, sizeof(*r));
    r->journal = INVALID_HANDLE_VALUE;
    r->program = program;
    if (!n) return;   /* manual start: console only */
    r->want_journal = 1;
    path = (wchar_t *)malloc(n * sizeof(wchar_t));
    if (path && GetEnvironmentVariableW(L"AVB_TEST_JOURNAL", path, n))
        r->journal = CreateFileW(path, FILE_APPEND_DATA, FILE_SHARE_READ, NULL, OPEN_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
    free(path);
    SetEnvironmentVariableW(L"AVB_TEST_JOURNAL", NULL);   /* processes the test starts do not write into its journal */
}

static __inline const char *avb_report_outcome(AVB_REPORT_OUTCOME o)
{
    switch (o) {
    case AVB_REPORT_SUCCESS:      return "SUCCESS";
    case AVB_REPORT_FAILED:       return "FAILED";
    case AVB_REPORT_NOT_REQUIRED: return "NOT_REQUIRED";
    case AVB_REPORT_NOT_VERIFIED: break;
    }
    return "NOT_VERIFIED";
}

static __inline void AvbReportInit(AVB_REPORT *r, AVB_REPORT_OUTCOME outcome, const char *reason)
{
    AVB_REPORT_BUFFER b;
    avb_report_open(r, &b, "init");
    avb_report_field(&b, "outcome", avb_report_outcome(outcome));
    avb_report_field(&b, "reason", reason);
    avb_report_close(r, &b);
}

static __inline void AvbReportCaseBegin(AVB_REPORT *r, const char *tc_id, const AVB_REPORT_ADAPTER *adapter_or_null)
{
    AVB_REPORT_BUFFER b, key;
    char **grown;
    size_t i;
    r->tc = tc_id;
    r->has_adapter = adapter_or_null != NULL;
    if (adapter_or_null) r->adapter = *adapter_or_null;
    r->repeat = 1;
    memset(&key, 0, sizeof(key));   /* as Get-AvbCaseKey: NET_LUID, else the index only keeps the records apart */
    avb_report_raw(&key, tc_id, strlen(tc_id));
    if (adapter_or_null && adapter_or_null->net_luid) {
        char luid[24];
        _snprintf_s(luid, sizeof(luid), _TRUNCATE, "0x%016llX", adapter_or_null->net_luid);
        avb_report_field(&key, "luid", luid);
    } else {
        avb_report_int(&key, "unresolved index", adapter_or_null ? adapter_or_null->index : -1);
    }
    grown = key.failed ? NULL : (char **)realloc(r->seen, (r->seen_count + 1) * sizeof(char *));
    if (grown) {
        r->seen = grown;
        for (i = 0; i < r->seen_count; i++)
            if (!strcmp(r->seen[i], key.text)) r->repeat++;
        r->seen[r->seen_count++] = key.text;
    } else {
        free(key.text);
    }
    avb_report_open(r, &b, "case-start");
    avb_report_case(r, &b);
    avb_report_close(r, &b);
}

static __inline void AvbReportAssert(AVB_REPORT *r, int ok, const char *what, const char *expected, const char *actual)
{
    AVB_REPORT_BUFFER b;
    avb_report_open(r, &b, "assert");
    avb_report_case(r, &b);
    avb_report_plain(&b, "ok", ok ? "true" : "false");
    avb_report_field(&b, "what", what);
    avb_report_field(&b, "expected", expected);
    avb_report_field(&b, "actual", actual);
    avb_report_close(r, &b);
}

static __inline void AvbReportCaseEnd(AVB_REPORT *r, AVB_VERDICT verdict, NTSTATUS ntstatus, const char *reason)
{
    AVB_REPORT_BUFFER b;
    char status[16];
    _snprintf_s(status, sizeof(status), _TRUNCATE, "0x%08X", (unsigned)ntstatus);
    avb_report_open(r, &b, "case-end");
    avb_report_case(r, &b);
    avb_report_field(&b, "verdict", avb_verdict_tag(verdict));
    avb_report_field(&b, "ntstatus", ntstatus == AVB_NTSTATUS_UNAVAILABLE ? NULL : status);
    avb_report_field(&b, "reason", reason);
    avb_report_close(r, &b);
    if (verdict == AVB_VERDICT_PASS) r->pass = 1;
    else if (verdict == AVB_VERDICT_FAIL) r->fail = 1;
    else if (verdict != AVB_VERDICT_SKIP_UNSUPPORTED && verdict != AVB_VERDICT_SKIP_NOT_IMPLEMENTED) r->open_result = 1;
    if (r->has_adapter) printf("[%s] %s/adapter:%d: %s\n", avb_verdict_tag(verdict), r->tc, r->adapter.index, reason ? reason : "");
    else printf("[%s] %s: %s\n", avb_verdict_tag(verdict), r->tc, reason ? reason : "");
    fflush(stdout);
}

static __inline void AvbReportCleanup(AVB_REPORT *r, AVB_REPORT_OUTCOME outcome, AVB_REPORT_REQUIRED required, const char *detail)
{
    AVB_REPORT_BUFFER b;
    avb_report_open(r, &b, "cleanup");
    avb_report_field(&b, "outcome", avb_report_outcome(outcome));
    avb_report_field(&b, "required", required == AVB_REPORT_REQUIRED_YES ? "YES" : required == AVB_REPORT_REQUIRED_NO ? "NO" : "UNKNOWN");
    avb_report_field(&b, "detail", detail);
    avb_report_close(r, &b);
}

/* Exit code as in tools/lib/AvbTestReport.ps1: 1 = FAIL, 3 = BLOCKED or INCONCLUSIVE, 2 = only skipped, 0 = otherwise. Init and
 * cleanup outcomes do not enter it. */
static __inline int AvbReportEnd(AVB_REPORT *r)
{
    AVB_REPORT_BUFFER b;
    int records = (int)r->seq;
    size_t i;
    avb_report_open(r, &b, "end");
    avb_report_int(&b, "records", records);
    avb_report_close(r, &b);
    if (r->journal != INVALID_HANDLE_VALUE) CloseHandle(r->journal);
    r->journal = INVALID_HANDLE_VALUE;
    for (i = 0; i < r->seen_count; i++) free(r->seen[i]);
    free(r->seen);
    r->seen = NULL; r->seen_count = 0;
    return r->fail ? 1 : r->open_result ? 3 : r->pass ? 0 : 2;
}
