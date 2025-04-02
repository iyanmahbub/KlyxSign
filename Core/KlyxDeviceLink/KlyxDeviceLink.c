/*
 * KlyxDeviceLink.c
 * Core/KlyxDeviceLink
 *
 * Clean-room C11 implementation of Lockdown plist framing, AFC packet
 * construction, and atomic cancellation tokens.
 */

#include "KlyxDeviceLink.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct KlyxDeviceCancel {
    atomic_int signalled;
};

static void write_u32_be(uint8_t *dst, uint32_t val) {
    dst[0] = (uint8_t)((val >> 24) & 0xFFU);
    dst[1] = (uint8_t)((val >> 16) & 0xFFU);
    dst[2] = (uint8_t)((val >> 8) & 0xFFU);
    dst[3] = (uint8_t)(val & 0xFFU);
}

static uint32_t read_u32_be(const uint8_t *src) {
    return ((uint32_t)src[0] << 24)
         | ((uint32_t)src[1] << 16)
         | ((uint32_t)src[2] << 8)
         | ((uint32_t)src[3]);
}

static void write_u64_le(uint8_t *dst, uint64_t val) {
    for (size_t i = 0; i < 8U; ++i) {
        dst[i] = (uint8_t)((val >> (i * 8U)) & 0xFFULL);
    }
}

static uint64_t read_u64_le(const uint8_t *src) {
    uint64_t val = 0;
    for (size_t i = 0; i < 8U; ++i) {
        val |= ((uint64_t)src[i]) << (i * 8U);
    }
    return val;
}

KlyxDeviceCancel *klyx_device_cancel_new(void) {
    KlyxDeviceCancel *token = (KlyxDeviceCancel *)calloc(1, sizeof(KlyxDeviceCancel));
    if (token != NULL) {
        atomic_init(&token->signalled, 0);
    }
    return token;
}

void klyx_device_cancel_signal(const KlyxDeviceCancel *token) {
    if (token != NULL) {
        KlyxDeviceCancel *mutable_token = (KlyxDeviceCancel *)(uintptr_t)token;
        atomic_store_explicit(&mutable_token->signalled, 1, memory_order_release);
    }
}

bool klyx_device_cancel_is_signalled(const KlyxDeviceCancel *token) {
    if (token == NULL) {
        return false;
    }
    return atomic_load_explicit(&token->signalled, memory_order_acquire) != 0;
}

void klyx_device_cancel_free(KlyxDeviceCancel *token) {
    free(token);
}

int klyx_lockdown_encode_frame(const uint8_t *payload,
                               size_t payload_len,
                               uint8_t *out_buf,
                               size_t out_cap,
                               size_t *out_written) {
    if ((payload == NULL && payload_len > 0U) || out_buf == NULL) {
        return -1;
    }
    if (payload_len > KLYX_LOCKDOWN_MAX_FRAME_BYTES) {
        return -1;
    }
    size_t total = 4U + payload_len;
    if (out_cap < total) {
        return -1;
    }
    write_u32_be(out_buf, (uint32_t)payload_len);
    if (payload_len > 0U) {
        memcpy(out_buf + 4U, payload, payload_len);
    }
    if (out_written != NULL) {
        *out_written = total;
    }
    return 0;
}

int klyx_lockdown_peek_frame_length(const uint8_t *header4,
                                    size_t avail_len,
                                    uint32_t *out_payload_len) {
    if (header4 == NULL || out_payload_len == NULL || avail_len < 4U) {
        return -1;
    }
    uint32_t len = read_u32_be(header4);
    if (len == 0U || len > KLYX_LOCKDOWN_MAX_FRAME_BYTES) {
        return -1;
    }
    *out_payload_len = len;
    return 0;
}

int klyx_afc_encode_header(const KlyxAFCHeader *hdr,
                           uint8_t *out_buf,
                           size_t out_cap) {
    if (hdr == NULL || out_buf == NULL || out_cap < KLYX_AFC_HEADER_SIZE) {
        return -1;
    }
    if (hdr->this_length < KLYX_AFC_HEADER_SIZE || hdr->entire_length < hdr->this_length) {
        return -1;
    }
    memcpy(out_buf, KLYX_AFC_MAGIC_BYTES, 8U);
    write_u64_le(out_buf + 8U, hdr->entire_length);
    write_u64_le(out_buf + 16U, hdr->this_length);
    write_u64_le(out_buf + 24U, hdr->packet_num);
    write_u64_le(out_buf + 32U, hdr->operation);
    return 0;
}

int klyx_afc_decode_header(const uint8_t *buf,
                           size_t buf_len,
                           KlyxAFCHeader *out_hdr) {
    if (buf == NULL || out_hdr == NULL || buf_len < KLYX_AFC_HEADER_SIZE) {
        return -1;
    }
    if (memcmp(buf, KLYX_AFC_MAGIC_BYTES, 8U) != 0) {
        return -1;
    }
    KlyxAFCHeader parsed;
    parsed.entire_length = read_u64_le(buf + 8U);
    parsed.this_length = read_u64_le(buf + 16U);
    parsed.packet_num = read_u64_le(buf + 24U);
    parsed.operation = read_u64_le(buf + 32U);
    if (parsed.this_length < KLYX_AFC_HEADER_SIZE || parsed.entire_length < parsed.this_length) {
        return -1;
    }
    *out_hdr = parsed;
    return 0;
}

int klyx_afc_build_make_dir(uint64_t packet_num,
                            const char *remote_path,
                            uint8_t *out_buf,
                            size_t out_cap,
                            size_t *out_written) {
    if (remote_path == NULL || out_buf == NULL) {
        return -1;
    }
    size_t path_len = strlen(remote_path) + 1U;
    if (path_len <= 1U || path_len > 4096U) {
        return -1;
    }
    size_t total = KLYX_AFC_HEADER_SIZE + path_len;
    if (out_cap < total) {
        return -1;
    }
    KlyxAFCHeader hdr = {
        .entire_length = (uint64_t)total,
        .this_length   = (uint64_t)total,
        .packet_num    = packet_num,
        .operation     = KLYX_AFC_OP_MAKE_DIR
    };
    if (klyx_afc_encode_header(&hdr, out_buf, out_cap) != 0) {
        return -1;
    }
    memcpy(out_buf + KLYX_AFC_HEADER_SIZE, remote_path, path_len);
    if (out_written != NULL) {
        *out_written = total;
    }
    return 0;
}

int klyx_afc_build_file_open(uint64_t packet_num,
                             uint64_t mode,
                             const char *remote_path,
                             uint8_t *out_buf,
                             size_t out_cap,
                             size_t *out_written) {
    if (remote_path == NULL || out_buf == NULL) {
        return -1;
    }
    size_t path_len = strlen(remote_path) + 1U;
    if (path_len <= 1U || path_len > 4096U) {
        return -1;
    }
    size_t total = KLYX_AFC_HEADER_SIZE + 8U + path_len;
    if (out_cap < total) {
        return -1;
    }
    KlyxAFCHeader hdr = {
        .entire_length = (uint64_t)total,
        .this_length   = (uint64_t)total,
        .packet_num    = packet_num,
        .operation     = KLYX_AFC_OP_FILE_OPEN
    };
    if (klyx_afc_encode_header(&hdr, out_buf, out_cap) != 0) {
        return -1;
    }
    write_u64_le(out_buf + KLYX_AFC_HEADER_SIZE, mode);
    memcpy(out_buf + KLYX_AFC_HEADER_SIZE + 8U, remote_path, path_len);
    if (out_written != NULL) {
        *out_written = total;
    }
    return 0;
}

int klyx_afc_build_file_write_header(uint64_t packet_num,
                                     uint64_t file_handle,
                                     size_t chunk_len,
                                     uint8_t *out_buf,
                                     size_t out_cap,
                                     size_t *out_written) {
    if (out_buf == NULL || out_cap < KLYX_AFC_HEADER_SIZE + 8U) {
        return -1;
    }
    size_t this_len = KLYX_AFC_HEADER_SIZE + 8U;
    uint64_t entire_len = (uint64_t)this_len + (uint64_t)chunk_len;
    KlyxAFCHeader hdr = {
        .entire_length = entire_len,
        .this_length   = (uint64_t)this_len,
        .packet_num    = packet_num,
        .operation     = KLYX_AFC_OP_FILE_WRITE
    };
    if (klyx_afc_encode_header(&hdr, out_buf, out_cap) != 0) {
        return -1;
    }
    write_u64_le(out_buf + KLYX_AFC_HEADER_SIZE, file_handle);
    if (out_written != NULL) {
        *out_written = this_len;
    }
    return 0;
}

int klyx_afc_build_file_close(uint64_t packet_num,
                              uint64_t file_handle,
                              uint8_t *out_buf,
                              size_t out_cap,
                              size_t *out_written) {
    if (out_buf == NULL || out_cap < KLYX_AFC_HEADER_SIZE + 8U) {
        return -1;
    }
    size_t total = KLYX_AFC_HEADER_SIZE + 8U;
    KlyxAFCHeader hdr = {
        .entire_length = (uint64_t)total,
        .this_length   = (uint64_t)total,
        .packet_num    = packet_num,
        .operation     = KLYX_AFC_OP_FILE_CLOSE
    };
    if (klyx_afc_encode_header(&hdr, out_buf, out_cap) != 0) {
        return -1;
    }
    write_u64_le(out_buf + KLYX_AFC_HEADER_SIZE, file_handle);
    if (out_written != NULL) {
        *out_written = total;
    }
    return 0;
}
