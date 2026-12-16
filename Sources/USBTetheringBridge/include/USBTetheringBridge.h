// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#ifndef USB_TETHERING_BRIDGE_H
#define USB_TETHERING_BRIDGE_H

#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    VRNDIS_DEVICE_MODE_UNKNOWN = 0,
    VRNDIS_DEVICE_MODE_RNDIS = 1,
    VRNDIS_DEVICE_MODE_CDC_NCM = 2,
    VRNDIS_DEVICE_MODE_CDC_ECM = 3,
    VRNDIS_DEVICE_MODE_ADB_ONLY = 4,
    VRNDIS_DEVICE_MODE_MTP_OR_CHARGING = 5
} vrndis_device_mode_t;

typedef struct {
    uint64_t location_id;
    uint16_t vendor_id;
    uint16_t product_id;
    uint8_t control_interface;
    uint8_t data_interface;
    bool has_adb;
    int32_t mode;
    char vendor_name[128];
    char product_name[128];
    char serial[128];
    char bsd_name[32];
} vrndis_device_info_t;

typedef struct {
    bool active;
    bool link_up;
    uint64_t location_id;
    uint64_t rx_bytes;
    uint64_t tx_bytes;
    uint64_t rx_packets;
    uint64_t tx_packets;
    uint32_t max_transfer_size;
    uint8_t mac[6];
    char host_interface[32];
    char peer_interface[32];
    char last_error[256];
} vrndis_session_stats_t;

typedef struct vrndis_session vrndis_session_t;

int vrndis_scan_devices(vrndis_device_info_t *out_devices, int max_devices);

vrndis_session_t *vrndis_start_session(uint64_t target_location_id, char *err_buf, int err_buf_len);
void vrndis_get_stats(vrndis_session_t *session, vrndis_session_stats_t *out_stats);
void vrndis_stop_session(vrndis_session_t *session);

#ifdef __cplusplus
}
#endif

#endif
