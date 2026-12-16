// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

#include "include/USBTetheringBridge.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/IOBSD.h>
#include <IOKit/usb/IOUSBLib.h>
#include <IOKit/usb/USBSpec.h>

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <net/bpf.h>
#include <net/ethernet.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <pthread.h>
#include <spawn.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

#define RNDIS_MSG_PACKET            0x00000001U
#define RNDIS_MSG_INITIALIZE        0x00000002U
#define RNDIS_MSG_INITIALIZE_CMPLT  0x80000002U
#define RNDIS_MSG_HALT              0x00000003U
#define RNDIS_MSG_QUERY             0x00000004U
#define RNDIS_MSG_QUERY_CMPLT       0x80000004U
#define RNDIS_MSG_SET               0x00000005U
#define RNDIS_MSG_SET_CMPLT         0x80000005U
#define RNDIS_MSG_KEEPALIVE         0x00000008U
#define RNDIS_MSG_KEEPALIVE_CMPLT   0x80000008U

#define RNDIS_OID_PACKET_FILTER     0x0001010EU
#define RNDIS_OID_PERM_MAC          0x01010101U
#define RNDIS_OID_CURR_MAC          0x01010102U

#define RNDIS_PACKET_FILTER_VALUE   0x0000000FU /* DIRECTED | MULTICAST | ALL_MULTICAST | BROADCAST */
#define RNDIS_STATUS_SUCCESS        0x00000000U
#define RNDIS_DATA_HDR_SIZE         44U
#define RNDIS_MAX_ETH_FRAME         1600U
#define RNDIS_RX_BUFFER_SIZE        65536U

struct vrndis_session {
    IOUSBDeviceInterface300 **dev_if;
    IOUSBInterfaceInterface300 **ctrl_if;
    IOUSBInterfaceInterface300 **data_if;

    uint64_t location_id;
    uint8_t ctrl_if_num;
    uint8_t data_if_num;
    uint8_t in_pipe;
    uint8_t out_pipe;
    uint16_t out_max_pkt;
    uint32_t max_transfer_size;
    uint8_t mac[6];

    int tx_bpf_fd;
    int rx_bpf_fd;
    uint32_t bpf_buf_len;
    char host_if[32];
    char peer_if[32];

    atomic_bool stop_requested;
    atomic_bool running;
    atomic_uint_fast64_t rx_bytes;
    atomic_uint_fast64_t tx_bytes;
    atomic_uint_fast64_t rx_packets;
    atomic_uint_fast64_t tx_packets;

    pthread_mutex_t err_lock;
    char last_error[256];

    pthread_t rx_thread;
    pthread_t tx_thread;
    bool rx_started;
    bool tx_started;
};

static uint32_t read_le32(const uint8_t *p) {
    return (uint32_t)p[0] |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

static void write_le32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFU);
    p[1] = (uint8_t)((v >> 8) & 0xFFU);
    p[2] = (uint8_t)((v >> 16) & 0xFFU);
    p[3] = (uint8_t)((v >> 24) & 0xFFU);
}

static void set_error(char *buf, int buf_len, const char *msg) {
    if (!buf || buf_len <= 0) return;
    strlcpy(buf, msg ? msg : "", (size_t)buf_len);
}

static void session_set_error(vrndis_session_t *s, const char *msg) {
    if (!s) return;
    pthread_mutex_lock(&s->err_lock);
    strlcpy(s->last_error, msg ? msg : "", sizeof(s->last_error));
    pthread_mutex_unlock(&s->err_lock);
}

static bool reg_read_string(io_registry_entry_t entry, CFStringRef key, char *out, size_t out_len) {
    if (!out || out_len == 0) return false;
    out[0] = '\0';
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFStringGetTypeID()) {
        ok = CFStringGetCString((CFStringRef)ref, out, (CFIndex)out_len, kCFStringEncodingUTF8);
    }
    CFRelease(ref);
    return ok && out[0] != '\0';
}

static bool reg_read_int(io_registry_entry_t entry, CFStringRef key, int64_t *out) {
    CFTypeRef ref = IORegistryEntryCreateCFProperty(entry, key, kCFAllocatorDefault, 0);
    if (!ref) return false;
    bool ok = false;
    if (CFGetTypeID(ref) == CFNumberGetTypeID()) {
        ok = CFNumberGetValue((CFNumberRef)ref, kCFNumberSInt64Type, out);
    }
    CFRelease(ref);
    return ok;
}

static bool is_rndis_control_triple(uint8_t cls, uint8_t sub, uint8_t proto) {
    if (cls == 0x02 && sub == 0x02 && proto == 0xFF) return true;
    if (cls == 0xE0 && sub == 0x01 && proto == 0x03) return true;
    if (cls == 0xEF && sub == 0x04 && proto == 0x01) return true;
    return false;
}

static bool is_known_android_vendor(uint16_t vid) {
    switch (vid) {
        case 0x04E8: /* Samsung */
        case 0x18D1: /* Google */
        case 0x2717: /* Xiaomi */
        case 0x2A70: /* OnePlus */
        case 0x22D9: /* Oppo / Realme */
        case 0x2D95: /* Vivo */
        case 0x22B8: /* Motorola */
        case 0x0B05: /* Asus */
        case 0x054C: /* Sony */
        case 0x1004: /* LG */
        case 0x12D1: /* Huawei */
        case 0x2B0E: /* Nothing */
        case 0x1782: /* Unisoc */
        case 0x0E8D: /* MediaTek */
        case 0x05C6: /* Qualcomm */
            return true;
        default:
            return false;
    }
}

static bool str_contains_ci(const char *haystack, const char *needle) {
    if (!haystack || !needle) return false;
    return strcasestr(haystack, needle) != NULL;
}

static bool is_android_product_or_vendor(const char *vendor, const char *product, uint16_t vid) {
    if (is_known_android_vendor(vid)) return true;
    if (str_contains_ci(vendor, "android") || str_contains_ci(product, "android")) return true;
    if (str_contains_ci(vendor, "samsung") || str_contains_ci(product, "samsung")) return true;
    if (str_contains_ci(vendor, "google") || str_contains_ci(product, "pixel")) return true;
    if (str_contains_ci(vendor, "xiaomi") || str_contains_ci(product, "redmi") || str_contains_ci(product, "poco")) return true;
    if (str_contains_ci(vendor, "oneplus") || str_contains_ci(product, "oneplus")) return true;
    if (str_contains_ci(vendor, "realme") || str_contains_ci(product, "oppo") || str_contains_ci(product, "vivo")) return true;
    if (str_contains_ci(vendor, "nothing") || str_contains_ci(product, "nothing")) return true;
    return false;
}

static bool find_child_bsd_name(io_service_t root, char *out, size_t out_len) {
    io_iterator_t iter = 0;
    if (IORegistryEntryCreateIterator(root, kIOServicePlane, kIORegistryIterateRecursively, &iter) != KERN_SUCCESS) {
        return false;
    }
    io_service_t entry;
    bool found = false;
    while ((entry = IOIteratorNext(iter)) != 0) {
        if (reg_read_string(entry, CFSTR(kIOBSDNameKey), out, out_len)) {
            found = true;
            IOObjectRelease(entry);
            break;
        }
        IOObjectRelease(entry);
    }
    IOObjectRelease(iter);
    return found;
}

typedef struct {
    uint8_t num;
    uint8_t cls;
    uint8_t sub;
    uint8_t proto;
    bool found;
} usb_if_desc_t;

int vrndis_scan_devices(vrndis_device_info_t *out_devices, int max_devices) {
    if (!out_devices || max_devices <= 0) return 0;

    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBDeviceClassName);
    if (!matching) return 0;

    io_iterator_t dev_iter = 0;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, matching, &dev_iter) != KERN_SUCCESS) {
        return 0;
    }

    int count = 0;
    io_service_t dev;
    while ((dev = IOIteratorNext(dev_iter)) != 0 && count < max_devices) {
        int64_t vid64 = 0, pid64 = 0, loc64 = 0;
        reg_read_int(dev, CFSTR(kUSBVendorID), &vid64);
        reg_read_int(dev, CFSTR(kUSBProductID), &pid64);
        reg_read_int(dev, CFSTR("locationID"), &loc64);

        uint16_t vid = (uint16_t)vid64;
        uint16_t pid = (uint16_t)pid64;
        if (vid == 0 || vid == 0x05AC) {
            IOObjectRelease(dev);
            continue;
        }

        vrndis_device_info_t info;
        memset(&info, 0, sizeof(info));
        info.location_id = (uint64_t)loc64;
        info.vendor_id = vid;
        info.product_id = pid;
        reg_read_string(dev, CFSTR("USB Vendor Name"), info.vendor_name, sizeof(info.vendor_name));
        if (info.vendor_name[0] == '\0') {
            reg_read_string(dev, CFSTR("kUSBVendorString"), info.vendor_name, sizeof(info.vendor_name));
        }
        reg_read_string(dev, CFSTR("USB Product Name"), info.product_name, sizeof(info.product_name));
        if (info.product_name[0] == '\0') {
            reg_read_string(dev, CFSTR("kUSBProductString"), info.product_name, sizeof(info.product_name));
        }
        reg_read_string(dev, CFSTR("USB Serial Number"), info.serial, sizeof(info.serial));
        if (info.serial[0] == '\0') {
            reg_read_string(dev, CFSTR("kUSBSerialNumberString"), info.serial, sizeof(info.serial));
        }

        usb_if_desc_t rndis_ctrl = {0};
        usb_if_desc_t cdc_data[8];
        int cdc_data_count = 0;
        usb_if_desc_t ncm_ctrl = {0};
        usb_if_desc_t ecm_ctrl = {0};
        bool has_mtp = false;
        bool has_adb = false;
        char eth_bsd[32] = {0};

        io_iterator_t child_iter = 0;
        if (IORegistryEntryGetChildIterator(dev, kIOServicePlane, &child_iter) == KERN_SUCCESS) {
            io_service_t child;
            while ((child = IOIteratorNext(child_iter)) != 0) {
                if (IOObjectConformsTo(child, "IOUSBHostInterface") || IOObjectConformsTo(child, "IOUSBInterface")) {
                    int64_t c = -1, s = -1, p = -1, n = -1;
                    reg_read_int(child, CFSTR("bInterfaceClass"), &c);
                    reg_read_int(child, CFSTR("bInterfaceSubClass"), &s);
                    reg_read_int(child, CFSTR("bInterfaceProtocol"), &p);
                    reg_read_int(child, CFSTR("bInterfaceNumber"), &n);
                    if (c >= 0 && s >= 0 && p >= 0 && n >= 0) {
                        uint8_t uc = (uint8_t)c, us = (uint8_t)s, up = (uint8_t)p, un = (uint8_t)n;
                        if (is_rndis_control_triple(uc, us, up) && !rndis_ctrl.found) {
                            rndis_ctrl = (usb_if_desc_t){ un, uc, us, up, true };
                        } else if (uc == 0x02 && us == 0x0D && !ncm_ctrl.found) {
                            ncm_ctrl = (usb_if_desc_t){ un, uc, us, up, true };
                        } else if (uc == 0x02 && us == 0x06 && !ecm_ctrl.found) {
                            ecm_ctrl = (usb_if_desc_t){ un, uc, us, up, true };
                        } else if (uc == 0x0A && cdc_data_count < 8) {
                            cdc_data[cdc_data_count++] = (usb_if_desc_t){ un, uc, us, up, true };
                            if (eth_bsd[0] == '\0') {
                                find_child_bsd_name(child, eth_bsd, sizeof(eth_bsd));
                            }
                        } else if (uc == 0x06 && us == 0x01 && up == 0x01) {
                            has_mtp = true;
                        } else if (uc == 0xFF && us == 0x42 && up == 0x01) {
                            has_adb = true;
                        }
                    }
                }
                IOObjectRelease(child);
            }
            IOObjectRelease(child_iter);
        }

        info.has_adb = has_adb;

        if (rndis_ctrl.found && cdc_data_count > 0) {
            uint8_t data_if_num = cdc_data[0].num;
            for (int i = 0; i < cdc_data_count; i++) {
                if (cdc_data[i].num == rndis_ctrl.num + 1) {
                    data_if_num = cdc_data[i].num;
                    break;
                }
            }
            info.mode = VRNDIS_DEVICE_MODE_RNDIS;
            info.control_interface = rndis_ctrl.num;
            info.data_interface = data_if_num;
            out_devices[count++] = info;
        } else if (ncm_ctrl.found) {
            info.mode = VRNDIS_DEVICE_MODE_CDC_NCM;
            info.control_interface = ncm_ctrl.num;
            strlcpy(info.bsd_name, eth_bsd, sizeof(info.bsd_name));
            out_devices[count++] = info;
        } else if (ecm_ctrl.found) {
            info.mode = VRNDIS_DEVICE_MODE_CDC_ECM;
            info.control_interface = ecm_ctrl.num;
            strlcpy(info.bsd_name, eth_bsd, sizeof(info.bsd_name));
            out_devices[count++] = info;
        } else if (is_android_product_or_vendor(info.vendor_name, info.product_name, vid) && (has_adb || has_mtp)) {
            info.mode = has_adb ? VRNDIS_DEVICE_MODE_ADB_ONLY : VRNDIS_DEVICE_MODE_MTP_OR_CHARGING;
            out_devices[count++] = info;
        }

        IOObjectRelease(dev);
    }

    IOObjectRelease(dev_iter);
    return count;
}

static bool run_cmd_wait(const char *path, char *const argv[], int *out_status) {
    pid_t pid = 0;
    int rc = posix_spawn(&pid, path, NULL, NULL, argv, environ);
    if (rc != 0) return false;
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return false;
    }
    if (out_status) *out_status = WIFEXITED(status) ? WEXITSTATUS(status) : -1;
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

static void destroy_feth_pair(const char *host_if, const char *peer_if) {
    if (host_if && host_if[0]) {
        char *argv_destroy[] = { "ifconfig", (char *)host_if, "destroy", NULL };
        run_cmd_wait("/sbin/ifconfig", argv_destroy, NULL);
    }
    if (peer_if && peer_if[0]) {
        char *argv_destroy[] = { "ifconfig", (char *)peer_if, "destroy", NULL };
        run_cmd_wait("/sbin/ifconfig", argv_destroy, NULL);
    }
}

static bool set_interface_lladdr(const char *iface, const uint8_t mac[6]) {
    int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return false;
    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, iface, sizeof(ifr.ifr_name));
    ifr.ifr_addr.sa_family = AF_LINK;
    ifr.ifr_addr.sa_len = ETHER_ADDR_LEN;
    memcpy(ifr.ifr_addr.sa_data, mac, ETHER_ADDR_LEN);
    int rc = ioctl(fd, SIOCSIFLLADDR, &ifr);
    close(fd);
    return rc >= 0;
}

static bool setup_feth_pair(vrndis_session_t *s, const uint8_t mac[6], char *err, int err_len) {
    char mac_str[32];
    snprintf(mac_str, sizeof(mac_str), "%02x:%02x:%02x:%02x:%02x:%02x",
             mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

    for (int base = 5000; base <= 5030; base += 2) {
        char host_name[32], peer_name[32];
        snprintf(host_name, sizeof(host_name), "feth%d", base);
        snprintf(peer_name, sizeof(peer_name), "feth%d", base + 1);
        if (if_nametoindex(host_name) != 0 || if_nametoindex(peer_name) != 0) {
            continue;
        }
        char *argv_create_h[] = { "ifconfig", host_name, "create", NULL };
        char *argv_create_p[] = { "ifconfig", peer_name, "create", NULL };
        char *argv_lladdr[] = { "ifconfig", host_name, "ether", mac_str, NULL };
        char *argv_peer[] = { "ifconfig", host_name, "peer", peer_name, NULL };
        char *argv_up_h[] = { "ifconfig", host_name, "mtu", "1500", "up", NULL };
        char *argv_up_p[] = { "ifconfig", peer_name, "mtu", "1500", "up", NULL };

        if (!run_cmd_wait("/sbin/ifconfig", argv_create_h, NULL)) {
            destroy_feth_pair(host_name, peer_name);
            continue;
        }
        if (!set_interface_lladdr(host_name, mac)) {
            (void)run_cmd_wait("/sbin/ifconfig", argv_lladdr, NULL);
        }
        if (!run_cmd_wait("/sbin/ifconfig", argv_create_p, NULL) ||
            !run_cmd_wait("/sbin/ifconfig", argv_peer, NULL) ||
            !run_cmd_wait("/sbin/ifconfig", argv_up_h, NULL) ||
            !run_cmd_wait("/sbin/ifconfig", argv_up_p, NULL)) {
            destroy_feth_pair(host_name, peer_name);
            continue;
        }
        strlcpy(s->host_if, host_name, sizeof(s->host_if));
        strlcpy(s->peer_if, peer_name, sizeof(s->peer_if));
        return true;
    }
    set_error(err, err_len, "Could not create feth virtual Ethernet pair (root helper required)");
    return false;
}

static int open_single_bpf(const char *iface, char *err, int err_len) {
    for (int i = 0; i < 256; i++) {
        char path[32];
        snprintf(path, sizeof(path), "/dev/bpf%d", i);
        int candidate = open(path, O_RDWR);
        if (candidate >= 0) {
            return candidate;
        }
        if (errno != EBUSY && errno != ENOENT) {
            if (errno == EACCES || errno == EPERM) {
                set_error(err, err_len, "Opening /dev/bpf requires root helper authorization");
                return -1;
            }
        }
    }
    (void)iface;
    set_error(err, err_len, "No free /dev/bpf device available");
    return -1;
}

static bool open_bpf(vrndis_session_t *s, char *err, int err_len) {
    int tx_fd = open_single_bpf(s->peer_if, err, err_len);
    if (tx_fd < 0) return false;

    u_int want_len = RNDIS_RX_BUFFER_SIZE;
    (void)ioctl(tx_fd, BIOCSBLEN, &want_len);

    struct ifreq ifr;
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, s->peer_if, sizeof(ifr.ifr_name));
    if (ioctl(tx_fd, BIOCSETIF, &ifr) < 0) {
        close(tx_fd);
        set_error(err, err_len, "BIOCSETIF failed on peer feth interface");
        return false;
    }

    u_int blen = 0;
    if (ioctl(tx_fd, BIOCGBLEN, &blen) < 0 || blen == 0) {
        blen = RNDIS_RX_BUFFER_SIZE;
    }

    u_int one = 1;
    u_int zero = 0;
    struct timeval rto;
    rto.tv_sec = 0;
    rto.tv_usec = 250000;
    (void)ioctl(tx_fd, BIOCIMMEDIATE, &one);
    (void)ioctl(tx_fd, BIOCPROMISC, &one);
    (void)ioctl(tx_fd, BIOCSSEESENT, &zero);
    (void)ioctl(tx_fd, BIOCSRTIMEOUT, &rto);

    int rx_fd = open_single_bpf(s->peer_if, err, err_len);
    if (rx_fd < 0) {
        close(tx_fd);
        return false;
    }
    memset(&ifr, 0, sizeof(ifr));
    strlcpy(ifr.ifr_name, s->peer_if, sizeof(ifr.ifr_name));
    if (ioctl(rx_fd, BIOCSETIF, &ifr) < 0) {
        close(rx_fd);
        close(tx_fd);
        set_error(err, err_len, "BIOCSETIF failed on RX bpf interface");
        return false;
    }
    (void)ioctl(rx_fd, BIOCSHDRCMPLT, &one);

    s->tx_bpf_fd = tx_fd;
    s->rx_bpf_fd = rx_fd;
    s->bpf_buf_len = blen;
    return true;
}

static kern_return_t usb_control_transfer(
    vrndis_session_t *s,
    uint8_t bmRequestType,
    uint8_t bRequest,
    uint16_t wValue,
    uint16_t wIndex,
    void *data,
    uint16_t wLength,
    uint32_t *out_len
) {
    IOUSBDevRequestTO req;
    memset(&req, 0, sizeof(req));
    req.bmRequestType = bmRequestType;
    req.bRequest = bRequest;
    req.wValue = wValue;
    req.wIndex = wIndex;
    req.wLength = wLength;
    req.pData = data;
    req.noDataTimeout = 2000;
    req.completionTimeout = 2000;

    kern_return_t kr = (*s->ctrl_if)->ControlRequestTO(s->ctrl_if, 0, &req);
    if (kr != KERN_SUCCESS && s->dev_if) {
        req.wLenDone = 0;
        kr = (*s->dev_if)->DeviceRequestTO(s->dev_if, &req);
    }
    if (out_len) *out_len = req.wLenDone;
    return kr;
}

static bool rndis_send_cmd(vrndis_session_t *s, uint8_t *msg, uint16_t len) {
    uint32_t done = 0;
    kern_return_t kr = usb_control_transfer(s, 0x21, 0x00, 0, s->ctrl_if_num, msg, len, &done);
    return kr == KERN_SUCCESS;
}

static bool rndis_recv_resp(vrndis_session_t *s, uint8_t *resp, uint16_t cap, uint32_t *out_len) {
    for (int attempt = 0; attempt < 25; attempt++) {
        uint32_t done = 0;
        memset(resp, 0, cap);
        kern_return_t kr = usb_control_transfer(s, 0xA1, 0x01, 0, s->ctrl_if_num, resp, cap, &done);
        if (kr == KERN_SUCCESS && done >= 12) {
            if (out_len) *out_len = done;
            return true;
        }
        usleep(15000);
    }
    return false;
}

static bool rndis_handshake(vrndis_session_t *s, char *err, int err_len) {
    uint8_t cmd[64];
    uint8_t resp[1024];
    uint32_t resp_len = 0;

    /* 1. REMOTE_NDIS_INITIALIZE_MSG */
    memset(cmd, 0, sizeof(cmd));
    write_le32(cmd + 0, RNDIS_MSG_INITIALIZE);
    write_le32(cmd + 4, 24);
    write_le32(cmd + 8, 1); /* RequestId */
    write_le32(cmd + 12, 1); /* MajorVersion */
    write_le32(cmd + 16, 0); /* MinorVersion */
    write_le32(cmd + 20, 16384); /* MaxTransferSize */

    if (!rndis_send_cmd(s, cmd, 24) || !rndis_recv_resp(s, resp, sizeof(resp), &resp_len)) {
        set_error(err, err_len, "RNDIS initialize handshake failed");
        return false;
    }
    if (resp_len < 52 || read_le32(resp + 0) != RNDIS_MSG_INITIALIZE_CMPLT || read_le32(resp + 12) != RNDIS_STATUS_SUCCESS) {
        set_error(err, err_len, "RNDIS device rejected initialization");
        return false;
    }
    uint32_t dev_max = read_le32(resp + 36);
    if (dev_max < 2048) dev_max = 16384;
    if (dev_max > 65536) dev_max = 65536;
    s->max_transfer_size = dev_max;

    /* 2. Query device MAC address (try CURRENT_ADDRESS, fallback PERMANENT_ADDRESS) */
    bool got_mac = false;
    uint32_t mac_oids[2] = { RNDIS_OID_CURR_MAC, RNDIS_OID_PERM_MAC };
    for (int i = 0; i < 2 && !got_mac; i++) {
        memset(cmd, 0, sizeof(cmd));
        write_le32(cmd + 0, RNDIS_MSG_QUERY);
        write_le32(cmd + 4, 28);
        write_le32(cmd + 8, (uint32_t)(2 + i));
        write_le32(cmd + 12, mac_oids[i]);
        write_le32(cmd + 16, 0);
        write_le32(cmd + 20, 20);
        write_le32(cmd + 24, 0);

        if (rndis_send_cmd(s, cmd, 28) && rndis_recv_resp(s, resp, sizeof(resp), &resp_len)) {
            if (resp_len >= 24 &&
                read_le32(resp + 0) == RNDIS_MSG_QUERY_CMPLT &&
                read_le32(resp + 12) == RNDIS_STATUS_SUCCESS) {
                uint32_t info_len = read_le32(resp + 16);
                uint32_t info_off = read_le32(resp + 20);
                uint32_t byte_off = 8U + info_off;
                if (info_len >= 6 && byte_off <= resp_len && (resp_len - byte_off) >= 6) {
                    const uint8_t *m = resp + byte_off;
                    bool non_zero = (m[0] | m[1] | m[2] | m[3] | m[4] | m[5]) != 0;
                    if (non_zero && (m[0] & 0x01U) == 0) {
                        memcpy(s->mac, m, 6);
                        got_mac = true;
                    }
                }
            }
        }
    }
    if (!got_mac) {
        uint64_t seed = s->location_id ^ 0x564F52535341ULL;
        s->mac[0] = 0x02;
        s->mac[1] = 0x56;
        s->mac[2] = (uint8_t)((seed >> 24) & 0xFF);
        s->mac[3] = (uint8_t)((seed >> 16) & 0xFF);
        s->mac[4] = (uint8_t)((seed >> 8) & 0xFF);
        s->mac[5] = (uint8_t)(seed & 0xFF);
    }

    /* 3. Set packet filter so RNDIS starts delivering frames */
    memset(cmd, 0, sizeof(cmd));
    write_le32(cmd + 0, RNDIS_MSG_SET);
    write_le32(cmd + 4, 32);
    write_le32(cmd + 8, 4);
    write_le32(cmd + 12, RNDIS_OID_PACKET_FILTER);
    write_le32(cmd + 16, 4);
    write_le32(cmd + 20, 20);
    write_le32(cmd + 24, 0);
    write_le32(cmd + 28, RNDIS_PACKET_FILTER_VALUE);

    if (!rndis_send_cmd(s, cmd, 32) || !rndis_recv_resp(s, resp, sizeof(resp), &resp_len)) {
        set_error(err, err_len, "RNDIS set packet filter failed");
        return false;
    }
    if (resp_len < 16 || read_le32(resp + 0) != RNDIS_MSG_SET_CMPLT || read_le32(resp + 12) != RNDIS_STATUS_SUCCESS) {
        set_error(err, err_len, "RNDIS device rejected packet filter");
        return false;
    }
    return true;
}

static void rndis_send_halt_best_effort(vrndis_session_t *s) {
    if (!s || !s->ctrl_if) return;
    uint8_t cmd[12];
    write_le32(cmd + 0, RNDIS_MSG_HALT);
    write_le32(cmd + 4, 12);
    write_le32(cmd + 8, 99);
    (void)rndis_send_cmd(s, cmd, 12);
}

static void *rx_thread_main(void *arg) {
    vrndis_session_t *s = (vrndis_session_t *)arg;
    uint32_t buf_cap = RNDIS_RX_BUFFER_SIZE;
    uint8_t *buf = (uint8_t *)malloc(buf_cap);
    if (!buf) {
        session_set_error(s, "Out of memory allocating USB RX buffer");
        atomic_store(&s->running, false);
        return NULL;
    }

    int consecutive_errors = 0;
    while (!atomic_load(&s->stop_requested)) {
        UInt32 rx_len = (UInt32)buf_cap;
        kern_return_t kr = (*s->data_if)->ReadPipeTO(s->data_if, s->in_pipe, buf, &rx_len, 800, 1000);
        if (atomic_load(&s->stop_requested)) break;

        if (kr == kIOUSBTransactionTimeout || kr == kIOReturnAborted) {
            continue;
        }
        if (kr == kIOUSBPipeStalled) {
            (*s->data_if)->ClearPipeStallBothEnds(s->data_if, s->in_pipe);
            continue;
        }
        if (kr == kIOReturnNoDevice || kr == kIOReturnNotResponding || kr == kIOReturnOffline) {
            session_set_error(s, "USB device disconnected");
            break;
        }
        if (kr != KERN_SUCCESS) {
            consecutive_errors++;
            if (consecutive_errors >= 10) {
                char msg[128];
                snprintf(msg, sizeof(msg), "USB bulk read failed (0x%x)", kr);
                session_set_error(s, msg);
                break;
            }
            usleep(10000);
            continue;
        }

        consecutive_errors = 0;
        if (rx_len < RNDIS_DATA_HDR_SIZE) continue;

        uint32_t offset = 0;
        while (offset + RNDIS_DATA_HDR_SIZE <= rx_len) {
            const uint8_t *hdr = buf + offset;
            uint32_t msg_type = read_le32(hdr + 0);
            uint32_t msg_len = read_le32(hdr + 4);
            if (msg_type != RNDIS_MSG_PACKET || msg_len < RNDIS_DATA_HDR_SIZE || offset + msg_len > rx_len) {
                break;
            }
            uint32_t data_off = read_le32(hdr + 8);
            uint32_t data_len = read_le32(hdr + 12);
            uint64_t payload_start = (uint64_t)offset + 8ULL + (uint64_t)data_off;
            if (data_len >= 14U &&
                data_len <= RNDIS_MAX_ETH_FRAME &&
                payload_start + data_len <= (uint64_t)offset + msg_len) {
                ssize_t written = write(s->rx_bpf_fd, buf + payload_start, data_len);
                if (written > 0) {
                    atomic_fetch_add(&s->rx_bytes, data_len);
                    atomic_fetch_add(&s->rx_packets, 1);
                }
            }
            offset += msg_len;
        }
    }

    free(buf);
    atomic_store(&s->running, false);
    return NULL;
}

static void *tx_thread_main(void *arg) {
    vrndis_session_t *s = (vrndis_session_t *)arg;
    uint8_t *bpf_buf = (uint8_t *)malloc(s->bpf_buf_len);
    uint8_t *usb_pkt = (uint8_t *)malloc(RNDIS_DATA_HDR_SIZE + RNDIS_MAX_ETH_FRAME + 4);
    if (!bpf_buf || !usb_pkt) {
        free(bpf_buf);
        free(usb_pkt);
        atomic_store(&s->running, false);
        return NULL;
    }

    while (!atomic_load(&s->stop_requested) && atomic_load(&s->running)) {
        ssize_t n = read(s->tx_bpf_fd, bpf_buf, s->bpf_buf_len);
        if (n == 0) {
            continue;
        }
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK || errno == ETIMEDOUT) {
                continue;
            }
            break;
        }

        uint8_t *cursor = bpf_buf;
        uint8_t *end = bpf_buf + n;
        while (cursor + sizeof(struct bpf_hdr) <= end && !atomic_load(&s->stop_requested)) {
            const struct bpf_hdr *bh = (const struct bpf_hdr *)cursor;
            if (bh->bh_hdrlen < 18U) break;
            if (cursor + bh->bh_hdrlen > end) break;
            const uint8_t *eth = cursor + bh->bh_hdrlen;
            uint32_t caplen = bh->bh_caplen;
            if (eth + caplen > end) break;

            if (caplen >= 14U && caplen <= RNDIS_MAX_ETH_FRAME) {
                uint32_t msg_len = RNDIS_DATA_HDR_SIZE + caplen;
                memset(usb_pkt, 0, RNDIS_DATA_HDR_SIZE);
                write_le32(usb_pkt + 0, RNDIS_MSG_PACKET);
                write_le32(usb_pkt + 4, msg_len);
                write_le32(usb_pkt + 8, 36U); /* DataOffset from offset 8 -> 44 */
                write_le32(usb_pkt + 12, caplen);
                memcpy(usb_pkt + RNDIS_DATA_HDR_SIZE, eth, caplen);

                kern_return_t kr = (*s->data_if)->WritePipeTO(s->data_if, s->out_pipe, usb_pkt, (UInt32)msg_len, 1500, 2000);
                if (kr == kIOUSBPipeStalled) {
                    (*s->data_if)->ClearPipeStallBothEnds(s->data_if, s->out_pipe);
                    kr = (*s->data_if)->WritePipeTO(s->data_if, s->out_pipe, usb_pkt, (UInt32)msg_len, 1500, 2000);
                }
                if (kr == KERN_SUCCESS) {
                    if (s->out_max_pkt > 0 && (msg_len % s->out_max_pkt) == 0) {
                        (void)(*s->data_if)->WritePipeTO(s->data_if, s->out_pipe, usb_pkt, 0, 1000, 1000);
                    }
                    atomic_fetch_add(&s->tx_bytes, caplen);
                    atomic_fetch_add(&s->tx_packets, 1);
                } else if (kr == kIOReturnNoDevice || kr == kIOReturnNotResponding || kr == kIOReturnOffline) {
                    session_set_error(s, "USB device disconnected during TX");
                    atomic_store(&s->running, false);
                    break;
                }
            }

            size_t advance = BPF_WORDALIGN((size_t)bh->bh_hdrlen + (size_t)bh->bh_caplen);
            if (advance == 0) break;
            cursor += advance;
        }
    }

    free(bpf_buf);
    free(usb_pkt);
    return NULL;
}

static bool open_usb_interface_object(io_service_t svc, IOUSBInterfaceInterface300 ***out_if) {
    IOCFPlugInInterface **plug = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(
            svc, kIOUSBInterfaceUserClientTypeID, kIOCFPlugInInterfaceID, &plug, &score) != KERN_SUCCESS || !plug) {
        return false;
    }
    IOUSBInterfaceInterface300 **intf = NULL;
    (*plug)->QueryInterface(plug, CFUUIDGetUUIDBytes(kIOUSBInterfaceInterfaceID300), (LPVOID *)&intf);
    (*plug)->Release(plug);
    if (!intf) return false;

    kern_return_t kr = (*intf)->USBInterfaceOpen(intf);
    if (kr == kIOReturnExclusiveAccess) {
        kr = (*intf)->USBInterfaceOpenSeize(intf);
    }
    if (kr != KERN_SUCCESS) {
        (*intf)->Release(intf);
        return false;
    }
    *out_if = intf;
    return true;
}

static bool locate_bulk_pipes(IOUSBInterfaceInterface300 **data_if, uint8_t *in_pipe, uint8_t *out_pipe, uint16_t *out_mps) {
    for (UInt8 alt = 0; alt <= 3; alt++) {
        if (alt > 0) {
            if ((*data_if)->SetAlternateInterface(data_if, alt) != KERN_SUCCESS) {
                continue;
            }
        }
        UInt8 num_eps = 0;
        if ((*data_if)->GetNumEndpoints(data_if, &num_eps) != KERN_SUCCESS || num_eps == 0) {
            continue;
        }
        uint8_t found_in = 0, found_out = 0;
        uint16_t found_mps = 512;
        for (UInt8 pipe = 1; pipe <= num_eps; pipe++) {
            UInt8 dir = 0, num = 0, xfer_type = 0, interval = 0;
            UInt16 mps = 0;
            if ((*data_if)->GetPipeProperties(data_if, pipe, &dir, &num, &xfer_type, &mps, &interval) == KERN_SUCCESS) {
                if (xfer_type == kUSBBulk) {
                    if (dir == kUSBIn && found_in == 0) {
                        found_in = pipe;
                    } else if (dir == kUSBOut && found_out == 0) {
                        found_out = pipe;
                        if (mps > 0) found_mps = mps;
                    }
                }
            }
        }
        if (found_in != 0 && found_out != 0) {
            *in_pipe = found_in;
            *out_pipe = found_out;
            *out_mps = found_mps;
            return true;
        }
    }
    return false;
}

vrndis_session_t *vrndis_start_session(uint64_t target_location_id, char *err_buf, int err_buf_len) {
    vrndis_device_info_t devices[16];
    int count = vrndis_scan_devices(devices, 16);
    const vrndis_device_info_t *selected = NULL;
    for (int i = 0; i < count; i++) {
        if (devices[i].mode == VRNDIS_DEVICE_MODE_RNDIS &&
            (target_location_id == 0 || devices[i].location_id == target_location_id)) {
            selected = &devices[i];
            break;
        }
    }
    if (!selected) {
        set_error(err_buf, err_buf_len, "No RNDIS USB tethering device found");
        return NULL;
    }

    CFMutableDictionaryRef matching = IOServiceMatching(kIOUSBDeviceClassName);
    io_iterator_t dev_iter = 0;
    if (!matching || IOServiceGetMatchingServices(kIOMainPortDefault, matching, &dev_iter) != KERN_SUCCESS) {
        set_error(err_buf, err_buf_len, "USB service lookup failed");
        return NULL;
    }

    io_service_t matched_dev = 0;
    io_service_t dev;
    while ((dev = IOIteratorNext(dev_iter)) != 0) {
        int64_t loc64 = 0;
        reg_read_int(dev, CFSTR("locationID"), &loc64);
        if ((uint64_t)loc64 == selected->location_id) {
            matched_dev = dev;
            break;
        }
        IOObjectRelease(dev);
    }
    IOObjectRelease(dev_iter);

    if (matched_dev == 0) {
        set_error(err_buf, err_buf_len, "Selected RNDIS USB device vanished");
        return NULL;
    }

    vrndis_session_t *s = (vrndis_session_t *)calloc(1, sizeof(vrndis_session_t));
    if (!s) {
        IOObjectRelease(matched_dev);
        set_error(err_buf, err_buf_len, "Out of memory");
        return NULL;
    }
    s->tx_bpf_fd = -1;
    s->rx_bpf_fd = -1;
    s->location_id = selected->location_id;
    s->ctrl_if_num = selected->control_interface;
    s->data_if_num = selected->data_interface;
    pthread_mutex_init(&s->err_lock, NULL);

    IOCFPlugInInterface **dev_plug = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(
            matched_dev, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID, &dev_plug, &score) == KERN_SUCCESS && dev_plug) {
        (*dev_plug)->QueryInterface(dev_plug, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID300), (LPVOID *)&s->dev_if);
        (*dev_plug)->Release(dev_plug);
    }

    if (s->dev_if) {
        UInt8 cfg = 0;
        if ((*s->dev_if)->GetConfiguration(s->dev_if, &cfg) == KERN_SUCCESS && cfg == 0) {
            (void)(*s->dev_if)->USBDeviceOpen(s->dev_if);
            (void)(*s->dev_if)->SetConfiguration(s->dev_if, 1);
            (void)(*s->dev_if)->USBDeviceClose(s->dev_if);
        }
    }

    io_service_t ctrl_svc = 0, data_svc = 0;
    io_iterator_t child_iter = 0;
    if (IORegistryEntryGetChildIterator(matched_dev, kIOServicePlane, &child_iter) == KERN_SUCCESS) {
        io_service_t child;
        while ((child = IOIteratorNext(child_iter)) != 0) {
            if (IOObjectConformsTo(child, "IOUSBHostInterface") || IOObjectConformsTo(child, "IOUSBInterface")) {
                int64_t n = -1;
                reg_read_int(child, CFSTR("bInterfaceNumber"), &n);
                if (n == s->ctrl_if_num && ctrl_svc == 0) {
                    ctrl_svc = child;
                    continue;
                }
                if (n == s->data_if_num && data_svc == 0) {
                    data_svc = child;
                    continue;
                }
            }
            IOObjectRelease(child);
        }
        IOObjectRelease(child_iter);
    }
    IOObjectRelease(matched_dev);

    if (ctrl_svc == 0 || data_svc == 0) {
        if (ctrl_svc) IOObjectRelease(ctrl_svc);
        if (data_svc) IOObjectRelease(data_svc);
        set_error(err_buf, err_buf_len, "Could not locate RNDIS control/data USB interfaces");
        vrndis_stop_session(s);
        return NULL;
    }

    bool opened_ctrl = open_usb_interface_object(ctrl_svc, &s->ctrl_if);
    bool opened_data = open_usb_interface_object(data_svc, &s->data_if);
    IOObjectRelease(ctrl_svc);
    IOObjectRelease(data_svc);

    if (!opened_ctrl || !opened_data) {
        set_error(err_buf, err_buf_len, "Could not claim RNDIS USB interfaces (exclusive access or permissions)");
        vrndis_stop_session(s);
        return NULL;
    }

    if (!locate_bulk_pipes(s->data_if, &s->in_pipe, &s->out_pipe, &s->out_max_pkt)) {
        set_error(err_buf, err_buf_len, "RNDIS bulk IN/OUT endpoints missing");
        vrndis_stop_session(s);
        return NULL;
    }

    if (!rndis_handshake(s, err_buf, err_buf_len)) {
        vrndis_stop_session(s);
        return NULL;
    }

    if (!setup_feth_pair(s, s->mac, err_buf, err_buf_len)) {
        vrndis_stop_session(s);
        return NULL;
    }

    if (!open_bpf(s, err_buf, err_buf_len)) {
        vrndis_stop_session(s);
        return NULL;
    }

    atomic_store(&s->stop_requested, false);
    atomic_store(&s->running, true);

    if (pthread_create(&s->rx_thread, NULL, rx_thread_main, s) != 0) {
        set_error(err_buf, err_buf_len, "Failed to start RNDIS RX thread");
        vrndis_stop_session(s);
        return NULL;
    }
    s->rx_started = true;

    if (pthread_create(&s->tx_thread, NULL, tx_thread_main, s) != 0) {
        set_error(err_buf, err_buf_len, "Failed to start RNDIS TX thread");
        vrndis_stop_session(s);
        return NULL;
    }
    s->tx_started = true;

    return s;
}

void vrndis_get_stats(vrndis_session_t *session, vrndis_session_stats_t *out_stats) {
    if (!out_stats) return;
    memset(out_stats, 0, sizeof(*out_stats));
    if (!session) return;

    out_stats->active = atomic_load(&session->running);
    out_stats->link_up = atomic_load(&session->running) && session->host_if[0] != '\0';
    out_stats->location_id = session->location_id;
    out_stats->rx_bytes = atomic_load(&session->rx_bytes);
    out_stats->tx_bytes = atomic_load(&session->tx_bytes);
    out_stats->rx_packets = atomic_load(&session->rx_packets);
    out_stats->tx_packets = atomic_load(&session->tx_packets);
    out_stats->max_transfer_size = session->max_transfer_size;
    memcpy(out_stats->mac, session->mac, 6);
    strlcpy(out_stats->host_interface, session->host_if, sizeof(out_stats->host_interface));
    strlcpy(out_stats->peer_interface, session->peer_if, sizeof(out_stats->peer_interface));

    pthread_mutex_lock(&session->err_lock);
    strlcpy(out_stats->last_error, session->last_error, sizeof(out_stats->last_error));
    pthread_mutex_unlock(&session->err_lock);
}

void vrndis_stop_session(vrndis_session_t *session) {
    if (!session) return;

    atomic_store(&session->stop_requested, true);
    atomic_store(&session->running, false);

    if (session->data_if) {
        if (session->in_pipe) (*session->data_if)->AbortPipe(session->data_if, session->in_pipe);
        if (session->out_pipe) (*session->data_if)->AbortPipe(session->data_if, session->out_pipe);
    }

    if (session->rx_started) {
        pthread_join(session->rx_thread, NULL);
        session->rx_started = false;
    }
    if (session->tx_started) {
        pthread_join(session->tx_thread, NULL);
        session->tx_started = false;
    }

    if (session->tx_bpf_fd >= 0) {
        close(session->tx_bpf_fd);
        session->tx_bpf_fd = -1;
    }
    if (session->rx_bpf_fd >= 0) {
        close(session->rx_bpf_fd);
        session->rx_bpf_fd = -1;
    }

    if (session->ctrl_if) {
        rndis_send_halt_best_effort(session);
        (*session->ctrl_if)->USBInterfaceClose(session->ctrl_if);
        (*session->ctrl_if)->Release(session->ctrl_if);
        session->ctrl_if = NULL;
    }
    if (session->data_if) {
        (*session->data_if)->USBInterfaceClose(session->data_if);
        (*session->data_if)->Release(session->data_if);
        session->data_if = NULL;
    }
    if (session->dev_if) {
        (*session->dev_if)->Release(session->dev_if);
        session->dev_if = NULL;
    }

    destroy_feth_pair(session->host_if, session->peer_if);
    pthread_mutex_destroy(&session->err_lock);
    free(session);
}
