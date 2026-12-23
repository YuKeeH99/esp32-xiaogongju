// ShengJian USB push-to-talk microphone for the ESP32-S3, ESP-IDF 6.0.
// No NVS, radios, speaker or console. I2S clocks run only for a live session.
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include "driver/gpio.h"
#include "driver/i2s_std.h"
#include "driver/usb_serial_jtag.h"
#include "esp_timer.h"
#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "ptt.h"

enum { PIN_BCLK = 5, PIN_WS = 4, PIN_DATA = 6, PIN_PTT = 0, PIN_TOUCH = 11 };
enum { FRAME = 320, RATE = 16000, MAX_FRAMES = 50 * 120, LEASE_MS = 2500 };
enum { BEACON = 1, BEGIN = 2, AUDIO = 3, END = 4, ABORT = 5, FAULT = 6 };
enum { HOST = 1, BUTTON = 2, LIMIT = 3, LOST = 4, AUDIO_ERROR = 5, CANCELLED = 6 };

static i2s_chan_handle_t rx;
static uint32_t session, seq;
static uint8_t recording;
static uint8_t owner;
static int64_t last_ping = -LEASE_MS, tail_at;
static int32_t stereo[FRAME * 2];
static int16_t mono[FRAME];
static uint8_t wire[18 + FRAME * 2];
static int32_t previous, filtered;
static int warm;

static int64_t millis(void) { return esp_timer_get_time() / 1000; }

static uint16_t crc16(const uint8_t *p, size_t n) {
    uint16_t crc = 0xffff;
    while (n--) {
        crc ^= (uint16_t)(*p++) << 8;
        for (int b = 0; b < 8; b++) {
            crc = (uint16_t)((crc << 1) ^ ((crc & 0x8000) ? 0x1021 : 0));
        }
    }
    return crc;
}

// ESP32-S3 stores integers little-endian. Never write raw C structs on USB.
static bool send_frame(uint8_t kind, uint8_t flags, const void *payload, uint16_t size) {
    if (size > sizeof mono) return false;
    memcpy(wire, "SJ1~", 4);
    wire[4] = kind;
    wire[5] = flags;
    memcpy(wire + 6, &size, 2);
    memcpy(wire + 8, &session, 4);
    memcpy(wire + 12, &seq, 4);
    if (size) memcpy(wire + 16, payload, size);
    uint16_t check = crc16(wire + 4, size + 12);
    memcpy(wire + 16 + size, &check, 2);
    int n = 18 + size;
    return usb_serial_jtag_write_bytes(wire, n, pdMS_TO_TICKS(45)) == n;
}

static esp_err_t setup_i2s(void) {
    i2s_chan_config_t ch = I2S_CHANNEL_DEFAULT_CONFIG(I2S_NUM_0, I2S_ROLE_MASTER);
    ch.dma_frame_num = 160;
    ch.dma_desc_num = 8;
    esp_err_t ret = i2s_new_channel(&ch, NULL, &rx);
    if (ret != ESP_OK) return ret;
    i2s_std_config_t cfg = {
        .clk_cfg = I2S_STD_CLK_DEFAULT_CONFIG(RATE),
        .slot_cfg = I2S_STD_PHILIPS_SLOT_DEFAULT_CONFIG(I2S_DATA_BIT_WIDTH_32BIT, I2S_SLOT_MODE_STEREO),
        .gpio_cfg = {.mclk = I2S_GPIO_UNUSED, .bclk = PIN_BCLK, .ws = PIN_WS,
                     .dout = I2S_GPIO_UNUSED, .din = PIN_DATA},
    };
    ret = i2s_channel_init_std_mode(rx, &cfg);
    gpio_set_pull_mode(PIN_DATA, GPIO_PULLDOWN_ONLY);
    return ret;
}

static void stop_capture(uint8_t kind, uint8_t why) {
    if (!recording) return;
    i2s_channel_disable(rx);
    recording = 0;
    owner = PTT_NONE;
    tail_at = 0;
    send_frame(kind, why, NULL, 0);
}

static void start_capture(uint8_t source) {
    if (recording || millis() - last_ping >= LEASE_MS) return;
    session++;
    seq = 0;
    previous = filtered = 0;
    warm = 0;
    tail_at = 0;
    if (i2s_channel_enable(rx) != ESP_OK) {
        send_frame(FAULT, AUDIO_ERROR, NULL, 0);
        return;
    }
    recording = source;
    if (!send_frame(BEGIN, source, NULL, 0)) stop_capture(ABORT, LOST);
}

static void pump(void) {
    size_t n = 0;
    if (i2s_channel_read(rx, stereo, sizeof stereo, &n, 90) != ESP_OK || n != sizeof stereo) {
        stop_capture(ABORT, AUDIO_ERROR);
        return;
    }
    // 24-bit left channel. Reject startup bias and DC before applying gain.
    for (int i = 0; i < FRAME; ++i) {
        int32_t x = stereo[2 * i] >> 8;
        filtered = (int32_t)(((int64_t)filtered * 1000) / 1024) + x - previous;
        previous = x;
        int32_t y = filtered / 32;
        if (warm < 1600) {
            ++warm;
            y = warm < 1280 ? 0 : y * (warm - 1280) / 320;
        }
        mono[i] = (int16_t)(y > 32767 ? 32767 : (y < -32768 ? -32768 : y));
    }
    if (!send_frame(AUDIO, recording, mono, sizeof mono)) {
        stop_capture(ABORT, LOST);
        return;
    }
    ++seq;
    if (seq >= MAX_FRAMES) stop_capture(END, LIMIT);
    else if (tail_at && millis() >= tail_at) stop_capture(END, recording);
}

static void commands(void) {
    static char line[32];
    static size_t pos = 0;
    static bool overflow = false;
    uint8_t buf[64];
    int n = usb_serial_jtag_read_bytes(buf, sizeof buf, 0);
    for (int i = 0; i < n; i++) {
        uint8_t c = buf[i];
        if (c == '\n') {
            line[pos] = 0;
            if (!overflow) {
                if (!strcmp(line, "SJ1 PING")) last_ping = millis();
                else if (!strcmp(line, "SJ1 START")) start_capture(HOST);
                else if (!strcmp(line, "SJ1 STOP") && recording && !tail_at) tail_at = millis() + 140;
                else if (!strcmp(line, "SJ1 CANCEL")) stop_capture(ABORT, CANCELLED);
            }
            pos = 0;
            overflow = false;
        } else if (pos < sizeof line - 1 && c >= 32 && c <= 126) {
            line[pos++] = (char)c;
        } else {
            overflow = true;
        }
    }
}

void app_main(void) {
    usb_serial_jtag_driver_config_t usb = {.tx_buffer_size = 8192, .rx_buffer_size = 1024};
    ESP_ERROR_CHECK(usb_serial_jtag_driver_install(&usb));
    gpio_config_t btn = {.pin_bit_mask = 1ULL << PIN_PTT, .mode = GPIO_MODE_INPUT,
                         .pull_up_en = GPIO_PULLUP_ENABLE};
    ESP_ERROR_CHECK(gpio_config(&btn));
    gpio_config_t touch = {.pin_bit_mask = 1ULL << PIN_TOUCH, .mode = GPIO_MODE_INPUT,
                           .pull_down_en = GPIO_PULLDOWN_ENABLE};
    ESP_ERROR_CHECK(gpio_config(&touch));
    bool ok = setup_i2s() == ESP_OK;
    int64_t next_hello = 0;
    ptt_inputs_t inputs = ptt_init(millis());
    uint8_t last_flags = 0;
    for (;;) {
        int64_t now = millis();
        if (ok) {
            commands();
            ptt_edges_t edges = ptt_scan(&inputs, now, !gpio_get_level(PIN_PTT), gpio_get_level(PIN_TOUCH));
            if (recording == BUTTON) {
                if (edges.pressed & owner) tail_at = 0;
                if ((edges.released & owner) && !tail_at) tail_at = now + 140;
            } else if (!recording && edges.pressed) {
                start_capture(BUTTON);
                if (recording == BUTTON) owner = ptt_pick(edges);
            }
            if (recording && now - last_ping >= LEASE_MS) stop_capture(ABORT, LOST);
        }
        if (recording) {
            pump();
        } else {
            uint8_t flags = ok ? ptt_flags(&inputs) : AUDIO_ERROR;
            if ((now >= next_hello || ((flags ^ last_flags) & (TOUCH_ARMED | TOUCH_DOWN))) &&
                usb_serial_jtag_is_connected()) {
                static const char board[] = "shengjian-s3/1";
                send_frame(ok ? BEACON : FAULT, flags, board, sizeof board - 1);
                last_flags = flags;
                next_hello = now + 500;
            }
            vTaskDelay(pdMS_TO_TICKS(5));
        }
    }
}
