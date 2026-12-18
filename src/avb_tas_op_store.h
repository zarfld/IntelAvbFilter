/*
 * avb_tas_op_store.h - the completed IOCTL_AVB_TAS_ACTIVATE records of one open instance (#352; store decision 2026-11-26, issue
 * comment 7197749021, and the #365 supplement 7197761605).
 *
 * Pure rules, no locking: the caller holds the open instance's store lock (AVB_OPEN_INSTANCE.tas_store_lock) for each call, and
 * holds it only for the call (never across the adapter claim, the adapter locks, MMIO or a wait). Not device-specific.
 *
 * Key: (originating file object, client_op_id); the store belongs to that file object's AVB_OPEN_INSTANCE, so duplicated or
 * inherited handles share it and independent CreateFile instances do not. An admitted request owns a reservation from step 1b until
 * its record is published; a duplicate of an active reservation or a retained record is refused without touching either.
 * Eight completed records, evicted oldest first by publication order (no wrapping counter); an active reservation is never evicted,
 * and an evicted id is free again once no reservation owns it. Lookup sees completed records only and only for the binding they
 * were made on: rebinding hides them, neither evicting them nor freeing their ids. No allocation: the records live in the instance,
 * a reservation in its request (AVB_TAS_OP_ACTIVE).
 */
#pragma once

#include "../include/avb_ioctl.h"

#define AVB_TAS_STORE_RECORDS 8u   /* completed records per open instance (#352 2026-11-26); no global quota (deferred) */

/* One admitted, not yet published request: its reservation of client_op_id. Owned by the request, linked into the store from step 1b
 * to the publication of its record */
typedef struct AVB_TAS_OP_ACTIVE {
    struct AVB_TAS_OP_ACTIVE *next;
    avb_u64 client_op_id;
} AVB_TAS_OP_ACTIVE;

typedef struct AVB_TAS_OP_STORE {
    AVB_TAS_OP_RECORD record[AVB_TAS_STORE_RECORDS];   /* the completed records, immutable once published */
    avb_u32 count;                                     /* records held, 0 to AVB_TAS_STORE_RECORDS */
    avb_u32 oldest;                                    /* index of the oldest held record */
    AVB_TAS_OP_ACTIVE *active;                         /* the reservations of the admitted requests not yet published */
} AVB_TAS_OP_STORE;

/* The retained record of id, or NULL */
static __inline const AVB_TAS_OP_RECORD *avb_tas_store_retained(const AVB_TAS_OP_STORE *s, avb_u64 id)
{
    avb_u32 i;

    for (i = 0; i < s->count; i++) {
        const AVB_TAS_OP_RECORD *r = &s->record[(s->oldest + i) % AVB_TAS_STORE_RECORDS];
        if (r->client_op_id == id) {
            return r;
        }
    }
    return NULL;
}

/* Step 1b: reserve id for the request owning a, atomically against every active reservation and every retained record. 1: reserved
 * (a is linked); 0: a duplicate, nothing changed */
static __inline int avb_tas_store_reserve(AVB_TAS_OP_STORE *s, AVB_TAS_OP_ACTIVE *a, avb_u64 id)
{
    const AVB_TAS_OP_ACTIVE *p;

    for (p = s->active; p != NULL; p = p->next) {
        if (p->client_op_id == id) {
            return 0;
        }
    }
    if (avb_tas_store_retained(s, id) != NULL) {
        return 0;
    }
    a->client_op_id = id;
    a->next = s->active;
    s->active = a;
    return 1;
}

/* Publication: the complete record rec of the request owning a becomes the newest retained record and a's reservation is released, in
 * one step, so the id never looks free in between. The ninth record evicts the oldest */
static __inline void avb_tas_store_publish(AVB_TAS_OP_STORE *s, AVB_TAS_OP_ACTIVE *a, const AVB_TAS_OP_RECORD *rec)
{
    AVB_TAS_OP_ACTIVE **pp;
    avb_u32 slot;

    for (pp = &s->active; *pp != NULL; pp = &(*pp)->next) {
        if (*pp == a) {
            *pp = a->next;
            break;
        }
    }
    a->next = NULL;
    if (s->count < AVB_TAS_STORE_RECORDS) {
        slot = (s->oldest + s->count) % AVB_TAS_STORE_RECORDS;
        s->count++;
    } else {
        slot = s->oldest;
        s->oldest = (s->oldest + 1u) % AVB_TAS_STORE_RECORDS;
    }
    s->record[slot] = *rec;
}

/* Query lookup of a non-zero id for the binding net_luid (#365 12.2 with the supplement): FOUND copies the complete record; an active,
 * unretained or other-binding id is NOT_FOUND (outcome unknown, never proof that no operation occurred) and out stays all 0 */
static __inline avb_u32 avb_tas_store_lookup(const AVB_TAS_OP_STORE *s, avb_u64 id, avb_u64 net_luid, AVB_TAS_OP_RECORD *out)
{
    const AVB_TAS_OP_RECORD *r = avb_tas_store_retained(s, id);

    memset(out, 0, sizeof(*out));
    if (r == NULL || r->net_luid != net_luid) {
        return AVB_TAS_LOOKUP_NOT_FOUND;
    }
    *out = *r;
    return AVB_TAS_LOOKUP_FOUND;
}
