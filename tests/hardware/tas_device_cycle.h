/* tas_device_cycle.h - device-cycle bounds shared by the TAS hardware tests (test_tas_activate, test_tas_isolated_arm,
 * test_tas_query_clean): the adapter's disable and enable, its return, the settle time after it, the pause between disable
 * and enable and the retry period while waiting for the adapter, its handle or its link.  The values are test parameters
 * of tests/Registry.json (program-source record of this header, generated tas_device_cycle_params.h, #486 AC-16): one
 * authored location instead of one copy per test. */
#ifndef TAS_DEVICE_CYCLE_H
#define TAS_DEVICE_CYCLE_H

#include "tas_device_cycle_params.h"   /* generated from tests/Registry.json (#486 AC-16) */

#define DISABLE_BOUND_MS     AVB_PARAM_TAS_CYCLE_DISABLE_BOUND_MS
#define ENABLE_BOUND_MS      AVB_PARAM_TAS_CYCLE_ENABLE_BOUND_MS
#define RETURN_BOUND_MS      AVB_PARAM_TAS_CYCLE_RETURN_BOUND_MS
#define SETTLE_MS            AVB_PARAM_TAS_CYCLE_SETTLE_MS
#define TAS_CYCLE_PAUSE_MS   AVB_PARAM_TAS_CYCLE_PAUSE_MS
#define TAS_CYCLE_RETRY_MS   AVB_PARAM_TAS_CYCLE_RETRY_MS

#endif /* TAS_DEVICE_CYCLE_H */
