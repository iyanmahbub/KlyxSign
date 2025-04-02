/*
 * KlyxDeviceLink.h
 * Core/KlyxDeviceLink
 *
 * Clean-room C11 framing primitives and atomic cancellation tokens for
 * Apple Lockdown length-prefixed property-list streams and Apple File
 * Conduit (AFC) packet headers over TCP / LocalDevVPN tunnels.
 */

#ifndef KLYX_DEVICE_LINK_H
#define KLYX_DEVICE_LINK_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Maximum accepted Lockdown plist frame size (16 MiB). */
#define KLYX_LOCKDOWN_MAX_FRAME_BYTES (16U * 1024U * 1024U)

/* AFC wire protocol constants ("CFA6LPAA", 40-byte packet header). */
#define KLYX_AFC_HEADER_SIZE 40U
#define KLYX_AFC_MAGIC_BYTES "CFA6LPAA"

enum {
    KLYX_AFC_OP_STATUS          = 0x00000001ULL,
    KLYX_AFC_OP_DATA            = 0x00000002ULL,
    KLYX_AFC_OP_READ_DIR        = 0x00000003ULL,
    KLYX_AFC_OP_REMOVE_PATH     = 0x00000008ULL,
    KLYX_AFC_OP_MAKE_DIR        = 0x00000009ULL,
    KLYX_AFC_OP_GET_FILE_INFO   = 0x0000000AULL,
    KLYX_AFC_OP_FILE_OPEN       = 0x0000000DULL,
    KLYX_AFC_OP_FILE_OPEN_RES   = 0x0000000EULL,
    KLYX_AFC_OP_FILE_READ       = 0x0000000FULL,
    KLYX_AFC_OP_FILE_WRITE      = 0x00000010ULL,
    KLYX_AFC_OP_FILE_CLOSE      = 0x00000014ULL
};

enum {
    KLYX_AFC_FOPEN_RDONLY       = 0x00000001ULL,
    KLYX_AFC_FOPEN_RW           = 0x00000002ULL,
    KLYX_AFC_FOPEN_WRONLY       = 0x00000003ULL,
    KLYX_AFC_FOPEN_WR           = 0x00000004ULL,
    KLYX_AFC_FOPEN_APPEND       = 0x00000005ULL
};

enum {
    KLYX_AFC_E_SUCCESS          = 0ULL
};

typedef struct KlyxDeviceCancel KlyxDeviceCancel;

typedef struct {
    uint64_t entire_length;
    uint64_t this_length;
    uint64_t packet_num;
    uint64_t operation;
} KlyxAFCHeader;

/* Thread-safe cancellation token */
KlyxDeviceCancel *klyx_device_cancel_new(void);
void klyx_device_cancel_signal(const KlyxDeviceCancel *token);
bool klyx_device_cancel_is_signalled(const KlyxDeviceCancel *token);
void klyx_device_cancel_free(KlyxDeviceCancel *token);

/* Lockdown 4-byte big-endian length-prefixed plist framing */
int klyx_lockdown_encode_frame(const uint8_t *payload,
                               size_t payload_len,
                               uint8_t *out_buf,
                               size_t out_cap,
                               size_t *out_written);

int klyx_lockdown_peek_frame_length(const uint8_t *header4,
                                    size_t avail_len,
                                    uint32_t *out_payload_len);

/* AFC 40-byte packet header codec */
int klyx_afc_encode_header(const KlyxAFCHeader *hdr,
                           uint8_t *out_buf,
                           size_t out_cap);

int klyx_afc_decode_header(const uint8_t *buf,
                           size_t buf_len,
                           KlyxAFCHeader *out_hdr);

int klyx_afc_build_make_dir(uint64_t packet_num,
                            const char *remote_path,
                            uint8_t *out_buf,
                            size_t out_cap,
                            size_t *out_written);

int klyx_afc_build_file_open(uint64_t packet_num,
                             uint64_t mode,
                             const char *remote_path,
                             uint8_t *out_buf,
                             size_t out_cap,
                             size_t *out_written);

int klyx_afc_build_file_write_header(uint64_t packet_num,
                                     uint64_t file_handle,
                                     size_t chunk_len,
                                     uint8_t *out_buf,
                                     size_t out_cap,
                                     size_t *out_written);

int klyx_afc_build_file_close(uint64_t packet_num,
                              uint64_t file_handle,
                              uint8_t *out_buf,
                              size_t out_cap,
                              size_t *out_written);

#ifdef __cplusplus
}
#endif

#endif /* KLYX_DEVICE_LINK_H */
