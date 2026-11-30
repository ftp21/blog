---
title: ESPHome on the Action LSC Smart Connect Aurora
description: ESPHome on the Action LSC Smart Connect Aurora lamp (BK7238), reverse engineering of the IR remote and touch pads, and Home Assistant dashboard to drive it all.
date: 2026-11-30T09:27:57Z
draft: false
tags:
- esphome
- home-assistant
- bk7238
- lsc
- action
categories:
- home-automation
toc: true
images:
- cover.png
---

![ESPHome on the LSC Aurora Lamp, plus IR remote](cover.png)

I bought [this floor lamp](https://www.action.com/it-it/p/3225183/lampada-da-terra-smart-lsc-smart-connect/) from Action. It is controlled through the "LSC Smart Connect" app, but at home I made a personal choice: no Tuya and no proprietary cloud for any IoT device.

At first glance the lamp is made of at least three light sources:

* the base lamp
* the light ring
* the rotating dome

It can also be controlled with an infrared remote and with two touch pads on the body.

## What I found online

A first search turned up [this thread on Elektroda](https://www.elektroda.com/rtvforum/topic4188279.html) and [this repository](https://github.com/seb5594/Action_Battleton_Eurodomest_LSC-Smart-Custom-Firmware-Collection), which has a precompiled ESPHome build for the **desk** version of the lamp.

None of the articles I found, though, kept the IR remote working.

## Flashing without opening the lamp

I was already getting ready to take the lamp apart when I found out that its SoC is a **BK7238**, which is compatible with [UnTuyaOS3](https://github.com/tuya-cloudcutter/UnTuyaOS3) (cloudcutter). Fun fact: the BK7238 is also called T1.

I installed the custom firmware for T1 that comes with the UnTuyaOS3 package and, without any hope, a Wi-Fi network showed up to configure ESPHome. :)

At that point I installed [seb5594's desk lamp release](https://github.com/seb5594/Action_Battleton_Eurodomest_LSC-Smart-Custom-Firmware-Collection/releases/tag/3225182-lsc-smart-connect-aurora-desk-lamp). Without the YAML file I couldn't change anything, so I leaned a bit on GLM-5.3 :)

By cross-checking the 309electronics post with Ghidra on seb5594's firmware I got a working YAML, but still without IR.

## The UART trick

309electronics describes two UARTs. On pin **P1** there is one of them, so I looked at it a bit and, sure enough, the bytes received changed when I pressed the IR remote buttons or the touch pads.

An example IR button:

```text {copy=false}
A4 80 96 47 FF
```

The UART frame is **5 bytes**, both for the IR remote and for the touch pads:

```text {copy=false}
byte:   [0]      [1]    [2]     [3]    [4]
name:   header   chk    seq     key    src
```

| Byte | Meaning |
|---|---|
| `[0]` header | In the parser it is `0xA0..0xAF`. It is the sync byte: bytes outside this range are dropped while the parser is waiting for the start of a frame. In the IR frames I saw it is always `0xA4`. I don't know what the low nibble means. |
| `[1]` chk | Checksum. |
| `[2]` seq | Variable byte, changes from one press to the next. The parser ignores it. |
| `[3]` key | Key code (IR) or the `0xFF` marker (touch). |
| `[4]` src | `0xFF` for IR, `0x01` or `0x02` for touch. |

### Checksum

Byte `[1]` is the sum of the other four bytes, modulo 256:

```text {copy=false}
chk = (b0 + b2 + b3 + b4) & 0xFF
```

### IR frame

```text {copy=false}
A4  chk  seq  KEY  FF
```

`KEY` is the key code (`47` projector power, `42` Bright-, `52` Bright+, and so on), and `src` is always `0xFF`.

* **Short press:** a frame with the press arrives, immediately followed by a release frame with a different `seq` and therefore a different `chk`.
* **Key held down:** identical frames repeat (same `seq`, same `chk`).

### Touch frame

```text {copy=false}
A?  chk  seq  FF  SRC        SRC = 01 projector, 02 base
```

Here `key` and `src` swap roles compared with IR: `key = 0xFF` is the "touch" marker and `src` tells you which pad was touched.

## The firmware

With all this I had everything I needed to rewrite a complete firmware with ESPHome. The IR remote and the touch pads work, and Home Assistant gets the three lights, the effects, the speed sliders and a "learn mode" switch that records the frames without running any action (handy if your remote has different codes).

The file is also available as [aurora-lamp.yaml](aurora-lamp.yaml).

{{% details summary="Full ESPHome firmware (aurora-lamp.yaml)" %}}

```yaml
# LSC Smart Aurora Desk Lamp (BK7238) - ESPHome firmware
#
# The lamp has three independent parts:
#   - Projector: RGBW (4 PWM channels) + rotation motor
#   - Base: adjustable warm/cold white light (2 PWM channels)
#   - Dome ring: addressable strip, 97 LEDs (SM16703)
# The IR remote and the base touch pads arrive over UART.
#
# The firmware structure is inspired by seb5594's firmware
# (reconstructed from its strings).
#
# BEFORE COMPILING you need these secrets (ESPHome secrets.yaml):
#   wifi_ssid, wifi_password   -> Wi-Fi credentials
#   api_encryption_key         -> API key: 32 bytes in base64. Generate it with
#                                 `openssl rand -base64 32` or with the ESPHome
#                                 "new device" wizard
#
# The first flash has to be done over serial (BK7238 UART flashing); later
# updates are OTA. Board "generic-bk7238-tuya", ESPHome 2026.x.

substitutions:
  friendly_name: "Aurora Lamp"

esphome:
  name: aurora-lamp
  friendly_name: ${friendly_name}

bk72xx:
  board: generic-bk7238-tuya

wifi:
  ssid: !secret wifi_ssid
  password: !secret wifi_password
  # fallback hotspot if the Wi-Fi network is not reachable
  ap:
    ssid: "Aurora-Lamp AP"

captive_portal:

api:
  encryption:
    key: !secret api_encryption_key

ota:
  - platform: esphome
    encryption:

logger:
  baud_rate: 0
  level: INFO   # to see every UART frame: level VERBOSE (log "keys", ESP_LOGV)
  logs:
    uart: NONE   # LibreTiny's blocking read_byte spams timeouts when RX is empty

# device web page (no authentication: remove it if you don't use it)
web_server:
  port: 80

uart:
  id: base_uart
  rx_pin: P1
  baud_rate: 9600
  rx_buffer_size: 256

# ------------------------------------------------------------------
# UART frame from the base: 5 bytes  [header][chk][seq][key][src]
#   header: 0xA0..0xAF (sync byte)
#   chk:    (header + seq + key + src) & 0xFF
#   seq:    variable byte, changes on every press
#   key:    IR key code, or 0xFF for touch
#   src:    0xFF for IR, 0x01 / 0x02 for the touch pads
#
# IR key map (key byte), verified on real remote frames:
#  Projector: 47 Power, 46 Mode (fixed colour + motor), 45 Auto (rainbow + motor)
#  Ring:      43 Power, 40 Speed+, 44 Speed-, 09 blue, 15 green, 07 red,
#             0D cyan, 19 magenta, 16 orange, 0C yellow, 18 Mode (rainbow)
#  Base:      5A Power, 1C CCT+ (colder), 08 CCT- (warmer)
#  General:   52 Bright+, 42 Bright- (they only adjust the base, the
#             strongest light)
#  Unmapped (log + "Last command" only): 4A (30 min), 5E (music note)
# Touch: src 01 = toggle projector, src 02 = toggle base, long press = ring.
#
# Effect speed: two sliders ("Ring speed" for Rainbow, Comet,
# Theater Chase, Aurora; "Projector speed" for Rainbow Fade, Disco,
# Police). Speed+/- on the remote acts on the ring and stays in sync with
# its slider. Random/Pulse/Strobe/Flicker on the projector and Twinkle/Fire
# on the ring have fixed timing: they do not follow the slider.
# Effects: two dropdown menus ("Projector effect", "Ring effect"),
# kept in sync with the active effect even when it changes from the remote.
#
# Parser behaviour:
#  - syncs only on the first byte of the frame (0xA0..0xAF); a partial
#    frame is dropped after 50 ms
#  - a short touch runs on RELEASE (200 ms without frames), so a long
#    press does not first toggle projector/base and then the ring
#  - after a long press, release frames are ignored for 600 ms
#  - auto-repeat while holding Bright+/-, CCT+/-, Speed+/- (Bright: every
#    120 ms after 4 frames, the others every 150 ms after 3)
#  - Bright: 6% steps with a 100 ms fade, minimum 5%
#  - last command published as a diagnostic text sensor
#  - POWER RESTORE (remote and touch): projector and ring remember the last
#    active effect (including "None" = fixed colour) and re-apply it when
#    switched back on; the colour itself is already kept by ESPHome. The
#    projector also remembers whether its motor was running. Values survive
#    reboots (flash). A plain turn_on from Home Assistant is left as is.
#  - logging: single frames are VERBOSE, only unmapped keys stay at INFO
#  - LEARN MODE (switch): keys trigger no actions, the full frame goes to
#    "Last command" and to the log (tag "learn"), one line per new frame
#    (repeats are not logged)
# ------------------------------------------------------------------
globals:
  - id: ring_speed
    type: float
    restore_value: false
    initial_value: '1.0'
  - id: head_speed
    type: float
    restore_value: false
    initial_value: '1.0'
  - id: head_color_idx
    type: int
    restore_value: false
    initial_value: '-1'
  # last active effect before switching off (restored by Power)
  - id: head_last_effect
    type: std::string
    restore_value: true
    max_restore_data_length: 24
    initial_value: '""'
  - id: ring_last_effect
    type: std::string
    restore_value: true
    max_restore_data_length: 24
    initial_value: '""'
  # was the projector motor running when it was switched off?
  - id: head_motor_last
    type: bool
    restore_value: true
    initial_value: 'false'

text_sensor:
  - platform: template
    id: last_ir
    name: "Last command"
    entity_category: diagnostic

number:
  # Ring effect speed (Rainbow, Comet, Theater Chase, Aurora)
  - platform: template
    id: effect_speed
    name: "Ring speed"
    icon: "mdi:speedometer"
    min_value: 0.25
    max_value: 6
    step: 0.05
    initial_value: 1.0
    optimistic: true
    restore_value: true
    mode: slider
    set_action:
      - lambda: |-
          id(ring_speed) = x;
  # Projector effect speed (Rainbow Fade, Disco, Police)
  - platform: template
    id: head_effect_speed
    name: "Projector speed"
    icon: "mdi:speedometer"
    min_value: 0.25
    max_value: 6
    step: 0.05
    initial_value: 1.0
    optimistic: true
    restore_value: true
    mode: slider
    set_action:
      - lambda: |-
          id(head_speed) = x;

# Dropdown menus to pick the effect (Home Assistant has no native effect
# selector for lights in its cards). The state is kept in sync by the
# on_state triggers of the two lights.
select:
  - platform: template
    id: head_effect_select
    name: "Projector effect"
    icon: "mdi:palette-swatch"
    options:
      - "None"
      - "Random"
      - "Pulse"
      - "Strobe"
      - "Flicker"
      - "Rainbow Fade"
      - "Disco"
      - "Police"
    optimistic: false
    set_action:
      - lambda: |-
          auto call = id(head).turn_on();
          call.set_effect(x);
          call.perform();
  - platform: template
    id: ring_effect_select
    name: "Ring effect"
    icon: "mdi:palette-swatch"
    options:
      - "None"
      - "Rainbow"
      - "Comet"
      - "Theater Chase"
      - "Twinkle"
      - "Fire"
      - "Aurora"
    optimistic: false
    set_action:
      - lambda: |-
          auto call = id(dome_ring).turn_on();
          call.set_effect(x);
          call.perform();

interval:
  - interval: 5ms
    then:
      - lambda: |-
          static uint8_t buf[5];
          static int idx = 0;
          static uint32_t last_byte_ms = 0;     // last byte received
          static uint32_t last_frame_ms = 0;    // last complete frame
          static uint8_t last_chk = 0xFF, last_src = 0xFF, last_key = 0xFF;
          static int repeats = 0;
          static bool long_fired = false;
          static bool touch_pending = false;    // short touch waiting for release
          static uint8_t touch_src = 0;
          static uint32_t suppress_until = 0;   // ignore release after a long press
          static uint32_t last_action_ms = 0;   // for auto-repeat
          static uint32_t last_ms_by_key[512] = {};
          // ring colour table (IR keys 0x07 0x15 0x09 0x16 0x19 0x0D 0x0C)
          static const uint8_t rc_key[7] = {0x07, 0x15, 0x09, 0x16, 0x19, 0x0D, 0x0C};
          static const float rc_rgb[7][3] = {
            {1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 0.35f, 0},
            {1, 0, 1}, {0, 1, 1}, {1, 1, 0}
          };
          static const float cct_presets[6] = {370, 333, 250, 222, 200, 154};
          static const uint8_t head_cols[8][3] = {
            {255, 0, 0}, {0, 255, 0}, {0, 0, 255}, {255, 90, 0},
            {255, 0, 255}, {0, 255, 255}, {255, 255, 0}, {255, 255, 255}
          };

          const uint32_t now = millis();

          // helpers (in ESPHome id(x) is a pointer)
          auto toggle = [](light::LightState *l) {
            auto c = l->current_values.is_on() ? l->turn_off() : l->turn_on();
            c.perform();
          };
          // projector power: when switching off, remember whether the motor
          // was running and stop it; when switching on, restore last effect
          // and motor
          auto power_head = []() {
            if (id(head).current_values.is_on()) {
              id(head_motor_last) = id(projector_motor).state;
              id(head).turn_off().perform();
              id(projector_motor).turn_off();
            } else {
              auto c = id(head).turn_on();
              const std::string &eff = id(head_last_effect);
              if (!eff.empty() && eff != "None")
                c.set_effect(eff);
              c.perform();
              if (id(head_motor_last))
                id(projector_motor).turn_on();
            }
          };
          // ring power: when switching on, restore the last effect
          auto power_ring = []() {
            if (id(dome_ring).current_values.is_on()) {
              id(dome_ring).turn_off().perform();
            } else {
              auto c = id(dome_ring).turn_on();
              const std::string &eff = id(ring_last_effect);
              if (!eff.empty() && eff != "None")
                c.set_effect(eff);
              c.perform();
            }
          };
          auto pub = [](const char *s) { id(last_ir).publish_state(s); };
          // brightness: base only (the strongest light), small steps with
          // a short fade for a smooth result
          auto adjust_brightness = [](float delta) {
            float v = id(base).current_values.get_brightness() + delta;
            v = v > 1.0f ? 1.0f : (v < 0.05f ? 0.05f : v);
            auto c = id(base).turn_on();
            c.set_brightness(v);
            c.set_transition_length(100);
            c.perform();
          };
          auto step_cct = [](int dir) {
            float cur = id(base).current_values.get_color_temperature();
            int best = 0; float bd = 1e9f;
            for (int i = 0; i < 6; i++) {
              float d = fabsf(cct_presets[i] - cur);
              if (d < bd) { bd = d; best = i; }
            }
            int next = best + dir;
            next = next < 0 ? 0 : (next > 5 ? 5 : next);
            auto c = id(base).turn_on(); c.set_color_temperature(cct_presets[next]); c.perform();
          };

          // stale partial frame: start over
          if (idx > 0 && now - last_byte_ms > 50)
            idx = 0;

          // available() guard: never blocks -> transitions and effects stay smooth
          while (id(base_uart).available()) {
            uint8_t b;
            if (!id(base_uart).read_byte(&b))
              break;
            last_byte_ms = now;
            // the first byte of a frame (header) is 0xA0..0xAF
            if (idx == 0 && (b < 0xA0 || b > 0xAF))
              continue;
            buf[idx++] = b;
            if (idx < 5)
              continue;
            idx = 0;

            ESP_LOGV("keys", "frame: %02X %02X %02X %02X %02X", buf[0], buf[1], buf[2], buf[3], buf[4]);
            const uint8_t chk = buf[1], key = buf[3], src = buf[4];
            const bool is_touch = (key == 0xFF);
            const uint32_t gap = now - last_frame_ms;
            last_frame_ms = now;

            // same event if same bytes and frames less than 400 ms apart
            bool same = (chk == last_chk && src == last_src && key == last_key && gap < 400);
            if (!same) { repeats = 0; long_fired = false; }
            else repeats++;
            last_chk = chk; last_src = src; last_key = key;

            // learn mode: no actions, only log + frame published
            // (one line per new frame, repeats are not logged)
            if (id(learn_mode).state) {
              touch_pending = false;
              if (repeats == 0) {
                char s[20];
                snprintf(s, sizeof(s), "%02X %02X %02X %02X %02X", buf[0], buf[1], buf[2], buf[3], buf[4]);
                ESP_LOGI("learn", "frame %s", s);
                pub(s);
              }
              continue;
            }

            // ---------------- TOUCH ----------------
            if (is_touch) {
              if (long_fired)
                suppress_until = now + 600;      // the burst goes on: extend
              // long press: ring
              if (repeats >= 12 && !long_fired) {
                long_fired = true;
                touch_pending = false;           // no short touch
                suppress_until = now + 600;
                power_ring();
                pub("touch_long");
                continue;
              }
              if (repeats != 0)
                continue;
              if ((int32_t) (suppress_until - now) > 0)
                continue;                        // release after a long press
              // gate: the base sends press + release with different counters
              uint32_t &t = last_ms_by_key[256 + src];
              if (now - t < 350)
                continue;
              t = now;
              touch_pending = true;              // runs on release
              touch_src = src;
              continue;
            }

            // ---------------- IR ----------------
            const bool is_bright = (key == 0x42 || key == 0x52);
            const bool repeatable = (is_bright || key == 0x1C ||
                                     key == 0x08 || key == 0x40 || key == 0x44);
            // held down: Bright repeats faster (120 ms) but starts after 4 frames
            const int hold_after = is_bright ? 4 : 3;
            const uint32_t hold_ms = is_bright ? 120 : 150;
            bool fire = false;
            if (repeats == 0) {
              // per-key gate: a second action on the SAME key within 350 ms
              // is the release frame. DIFFERENT keys are never blocked.
              if (now - last_ms_by_key[key] >= 350)
                fire = true;
            } else if (repeatable && repeats >= hold_after && now - last_action_ms >= hold_ms) {
              fire = true;                       // key held down
            }
            if (!fire)
              continue;
            last_ms_by_key[key] = now;
            last_action_ms = now;

            if (repeats == 0) {
              char s[8];
              snprintf(s, sizeof(s), "0x%02X", key);
              pub(s);
            }

            // fixed ring colours
            bool handled = false;
            for (int i = 0; i < 7; i++) {
              if (rc_key[i] == key) {
                auto c = id(dome_ring).turn_on();
                c.set_effect("none");
                c.set_rgb(rc_rgb[i][0], rc_rgb[i][1], rc_rgb[i][2]);
                c.perform();
                handled = true;
                break;
              }
            }
            if (handled)
              continue;

            switch (key) {
              case 0x47:    // Projector Power (off: also stops the motor)
                power_head();
                break;
              case 0x46: {  // Projector Mode: cycle fixed colours, motor on
                id(head_color_idx) = (id(head_color_idx) + 1) % 8;
                const uint8_t *col = head_cols[id(head_color_idx)];
                if (!id(projector_motor).state)
                  id(projector_motor).turn_on();
                auto c = id(head).turn_on();
                c.set_effect("none");
                c.set_rgb(col[0] / 255.0f, col[1] / 255.0f, col[2] / 255.0f);
                c.set_white(0.0f);
                c.perform();
                break;
              }
              case 0x45: {  // Projector Auto: motor on + auto rainbow
                if (!id(projector_motor).state)
                  id(projector_motor).turn_on();
                auto c = id(head).turn_on();
                c.set_effect("Rainbow Fade");
                c.perform();
                break;
              }
              case 0x43:    // Ring Power
                power_ring();
                break;
              case 0x5A:    // Base Power
                toggle(id(base));
                break;
              case 0x40: {  // Ring Speed+ (also updates the slider)
                float s = id(ring_speed) * 1.5f;
                s = s > 6.0f ? 6.0f : s;
                id(ring_speed) = s;
                id(effect_speed).publish_state(s);
                break;
              }
              case 0x44: {  // Ring Speed-
                float s = id(ring_speed) / 1.5f;
                s = s < 0.25f ? 0.25f : s;
                id(ring_speed) = s;
                id(effect_speed).publish_state(s);
                break;
              }
              case 0x18: { auto c = id(dome_ring).turn_on(); c.set_effect("Rainbow"); c.perform(); break; }  // Ring Mode
              case 0x1C: step_cct(+1); break;    // Base CCT+: towards cold
              case 0x08: step_cct(-1); break;    // Base CCT-: towards warm
              case 0x52: adjust_brightness(+0.06f); break;  // Bright+ (base)
              case 0x42: adjust_brightness(-0.06f); break;  // Bright- (base)
              default:
                ESP_LOGI("keys", "Unmapped IR key: 0x%02X", key);
            }
          }

          // short touch: runs when frames stop (release)
          if (touch_pending && now - last_frame_ms > 200) {
            touch_pending = false;
            if (touch_src == 0x01) { power_head(); pub("touch_projector"); }
            else if (touch_src == 0x02) { toggle(id(base)); pub("touch_base"); }
          }

script:
  # Cuts power to the strip only after any fade has finished, and only if
  # the light is really off
  - id: ring_power_off
    mode: restart
    then:
      - delay: 2s
      - if:
          condition:
            light.is_off: dome_ring
          then:
            - switch.turn_off: ring_power

output:
  # --- head: RGBW projector ---
  - platform: libretiny_pwm
    id: head_red
    pin: P7
    frequency: 1 kHz
  - platform: libretiny_pwm
    id: head_green
    pin: P26
    frequency: 1 kHz
  - platform: libretiny_pwm
    id: head_blue
    pin: P6
    frequency: 1 kHz
  - platform: libretiny_pwm
    id: head_white
    pin: P24
    frequency: 1 kHz
  # --- base: CCT ---
  - platform: libretiny_pwm
    id: base_warm
    pin: P8
    frequency: 1 kHz
  - platform: libretiny_pwm
    id: base_cold
    pin: P9
    frequency: 1 kHz

light:
  - platform: rgbw
    id: head
    name: "Projector"
    red: head_red
    green: head_green
    blue: head_blue
    white: head_white
    restore_mode: RESTORE_DEFAULT_OFF
    gamma_correct: 2.2
    # keeps the "Projector effect" menu in sync with the active effect and
    # remembers the last effect while the light is on (remote_values = requested
    # state, so a fade-out does not wipe it)
    on_state:
      - lambda: |-
          static std::string last;
          std::string e = id(head).get_effect_name();
          if (e != last) {
            last = e;
            id(head_effect_select).publish_state(e);
          }
          if (id(head).remote_values.is_on() && e != id(head_last_effect))
            id(head_last_effect) = e;
    effects:
      - random:
          name: "Random"
          transition_length: 3s
          update_interval: 7s
      - pulse:
          name: "Pulse"
          transition_length: 1s
          update_interval: 2s
      - strobe:
          name: "Strobe"
      - flicker:
          name: "Flicker"
          alpha: 0.9
          intensity: 0.05
      - lambda:
          name: "Rainbow Fade"
          update_interval: 100ms
          lambda: |-
            static float t = 0;
            t += 0.09f * id(head_speed);
            auto call = id(head).turn_on();
            call.set_brightness(1.0f);
            call.set_transition_length(0);
            call.set_red((sinf(t) + 1.0f) * 0.5f);
            call.set_green((sinf(t + 2.094f) + 1.0f) * 0.5f);
            call.set_blue((sinf(t + 4.188f) + 1.0f) * 0.5f);
            call.set_white(0.0f);
            call.perform();
      - lambda:
          name: "Disco"
          update_interval: 50ms
          lambda: |-
            // one colour change every 250 ms at speed 1
            static float t = 0;
            static float acc = 0;
            acc += 0.2f * id(head_speed);
            if (acc < 1.0f)
              return;
            acc -= 1.0f;
            t += 1.7f;
            auto call = id(head).turn_on();
            call.set_brightness(1.0f);
            call.set_transition_length(0);
            call.set_red(fabsf(sinf(t)));
            call.set_green(fabsf(sinf(t * 1.31f + 1.0f)));
            call.set_blue(fabsf(sinf(t * 0.73f + 2.0f)));
            call.set_white(0.0f);
            call.perform();
      - lambda:
          name: "Police"
          update_interval: 50ms
          lambda: |-
            // red/blue alternation every 350 ms at speed 1
            static bool flip = false;
            static float acc = 0;
            acc += (50.0f / 350.0f) * id(head_speed);
            if (acc < 1.0f)
              return;
            acc -= 1.0f;
            flip = !flip;
            auto call = id(head).turn_on();
            call.set_brightness(1.0f);
            call.set_transition_length(0);
            if (flip) {
              call.set_red(1.0f); call.set_green(0.0f); call.set_blue(0.0f);
            } else {
              call.set_red(0.0f); call.set_green(0.0f); call.set_blue(1.0f);
            }
            call.set_white(0.0f);
            call.perform();
  - platform: cwww
    id: base
    name: "Base"
    cold_white: base_cold
    warm_white: base_warm
    cold_white_color_temperature: 6500 K
    warm_white_color_temperature: 2700 K
    constant_brightness: true
    restore_mode: RESTORE_DEFAULT_OFF
  # --- Addressable dome ring (SM16703 on P16, 97 LEDs, GRB) ---
  - platform: beken_spi_led_strip
    id: dome_ring
    name: "Dome ring"
    pin: 16
    num_leds: 97
    chipset: SM16703
    channel_colors: GRB
    restore_mode: RESTORE_DEFAULT_OFF
    on_turn_on:
      - switch.turn_on: ring_power
    on_turn_off:
      - script.execute: ring_power_off
    # keeps the "Ring effect" menu in sync with the active effect and
    # remembers the last effect while the light is on
    on_state:
      - lambda: |-
          static std::string last;
          std::string e = id(dome_ring).get_effect_name();
          if (e != last) {
            last = e;
            id(ring_effect_select).publish_state(e);
          }
          if (id(dome_ring).remote_values.is_on() && e != id(ring_last_effect))
            id(ring_last_effect) = e;
    effects:
      - addressable_lambda:
          name: "Rainbow"
          update_interval: 30ms
          lambda: |-
            static float t = 0;
            t += 0.15f * id(ring_speed);
            const int N = it.size();
            for (int i = 0; i < N; i++) {
              float hue = (float) i / N * 6.2832f + t;
              it[i] = Color((sinf(hue) + 1.0f) * 127.5f,
                            (sinf(hue + 2.094f) + 1.0f) * 127.5f,
                            (sinf(hue + 4.188f) + 1.0f) * 127.5f);
            }
      - addressable_lambda:
          name: "Comet"
          update_interval: 30ms
          lambda: |-
            static float fpos = 0;
            static int pos = 0;
            static int dir = 1;
            const int N = it.size();
            fpos += id(ring_speed);
            while (fpos >= 1.0f) { fpos -= 1.0f; pos += dir;
              if (pos <= 0) { pos = 0; dir = 1; }
              if (pos >= N - 1) { pos = N - 1; dir = -1; } }
            for (int i = 0; i < N; i++) {
              Color c = Color(it[i].get_red(), it[i].get_green(), it[i].get_blue());
              c *= 0.82f;
              it[i] = c;
            }
            it[pos] = current_color;
      - addressable_lambda:
          name: "Theater Chase"
          update_interval: 80ms
          lambda: |-
            static uint8_t frame = 0;
            static float facc = 0;
            facc += id(ring_speed);
            while (facc >= 1.0f) { facc -= 1.0f; frame++; }
            const int N = it.size();
            for (int i = 0; i < N; i++) {
              if (((i + frame) % 4) < 2)
                it[i] = current_color;
              else
                it[i] = Color(0, 0, 0);
            }
      - addressable_lambda:
          name: "Twinkle"
          update_interval: 40ms
          lambda: |-
            static uint8_t bright[128];
            const int N = it.size();
            for (int i = 0; i < N; i++)
              bright[i] = bright[i] > 10 ? bright[i] - 10 : 0;
            for (int k = 0; k < 2; k++)
              bright[rand() % N] = 255;
            for (int i = 0; i < N; i++)
              it[i] = current_color * (bright[i] / 255.0f);
      - addressable_lambda:
          name: "Fire"
          update_interval: 40ms
          lambda: |-
            static uint8_t heat[128];
            const int N = it.size();
            // cool down
            for (int i = 0; i < N; i++) {
              int cool = rand() % ((50 * 10 / N) + 2);
              heat[i] = heat[i] > cool ? heat[i] - cool : 0;
            }
            // spread the heat upwards
            for (int i = N - 1; i >= 2; i--)
              heat[i] = (heat[i - 1] + heat[i - 2] + heat[i - 2]) / 3;
            // sparks at the bottom
            if (rand() % 255 < 120) {
              int pos = rand() % 3;
              int add = 160 + rand() % 95;
              heat[pos] = (heat[pos] + add > 255) ? 255 : heat[pos] + add;
            }
            // map heat -> colour
            for (int i = 0; i < N; i++) {
              uint8_t h = heat[i];
              Color c;
              if (h < 64)       c = Color(h * 4, 0, 0);
              else if (h < 128) c = Color(255, (h - 64) * 4, 0);
              else if (h < 192) c = Color(255, 255, (h - 128) * 4);
              else              c = Color(255, 255, 255);
              it[i] = c;
            }
      - addressable_lambda:
          name: "Aurora"
          update_interval: 30ms
          lambda: |-
            static float t = 0;
            t += 0.06f * id(ring_speed);
            const int N = it.size();
            const float blob_pos[3] = {
              (sinf(t * 0.70f) * 0.5f + 0.5f) * N,
              (sinf(t * 0.43f + 2.1f) * 0.5f + 0.5f) * N,
              (cosf(t * 0.31f + 4.2f) * 0.5f + 0.5f) * N
            };
            const float blob_col[3][3] = {
              {255, 40, 120},   // pink
              {40, 120, 255},   // blue
              {120, 255, 60}    // green
            };
            for (int i = 0; i < N; i++) {
              float r = 0, g = 0, b = 0;
              for (int k = 0; k < 3; k++) {
                float d = fabsf(i - blob_pos[k]);
                if (d > N / 2.0f) d = N - d;      // ring: wrap-around
                float w = (d < 14.0f) ? (1.0f - d / 14.0f) : 0.0f;
                w = w * w;
                r += blob_col[k][0] * w;
                g += blob_col[k][1] * w;
                b += blob_col[k][2] * w;
              }
              uint8_t rr = r > 255 ? 255 : (uint8_t) r;
              uint8_t gg = g > 255 ? 255 : (uint8_t) g;
              uint8_t bb = b > 255 ? 255 : (uint8_t) b;
              it[i] = Color(rr, gg, bb);
            }

switch:
  - platform: gpio
    id: projector_motor
    name: "Projector rotation"
    pin: P23
    restore_mode: RESTORE_DEFAULT_OFF
  - platform: gpio
    id: ring_power
    name: "Ring power"
    pin: P22
    internal: true
    restore_mode: RESTORE_DEFAULT_OFF
  # While this switch is on the remote triggers no actions: it only records
  # frames (it turns itself off on every reboot)
  - platform: template
    id: learn_mode
    name: "Remote learn mode"
    optimistic: true
    restore_mode: ALWAYS_OFF
```

{{% /details %}}

## The Home Assistant view

Here is the view I use to manage the lamp. It needs two custom cards, [more-info-card](https://github.com/thomasloven/lovelace-more-info-card) and [vertical-stack-in-card](https://github.com/ofekashery/vertical-stack-in-card), and the entity IDs assume the device is called "Aurora Lamp". Also available as [dashboard-view.yaml](dashboard-view.yaml).

{{% details summary="Home Assistant view (dashboard-view.yaml)" %}}

```yaml
# Aurora Lamp - Home Assistant dashboard view (sub-view)
#
# Paste this as a new item under "views:" in the dashboard raw configuration
# (Edit dashboard -> three dots -> Raw configuration editor).
#
# Requirements:
#   - Custom cards (install via HACS or manually, then add them as resources):
#       * more-info-card          https://github.com/thomasloven/lovelace-more-info-card
#       * vertical-stack-in-card  https://github.com/ofekashery/vertical-stack-in-card
#   - Entity IDs below assume the device is named "Aurora Lamp" in ESPHome
#     (friendly_name "Aurora Lamp") with the aurora-lamp.yaml firmware.
#     If your entities have different IDs, search/replace them.
#
# To open this view, link to it from another card, e.g.:
#   tap_action:
#     action: navigate
#     navigation_path: /lovelace/lamp
# (adjust /lovelace/ to your dashboard's URL path)

- title: Lamp
  path: lamp
  subview: true
  back_path: /lovelace/0   # change to the view/dashboard you want "back" to go to
  cards:
    - type: vertical-stack
      cards:
        # ---- Base: native-looking light dialog + white colour-temperature presets ----
        - type: custom:vertical-stack-in-card
          cards:
            - type: custom:more-info-card
              entity: light.aurora_lamp_base
            - type: picture-elements
              # transparent image, only used as a canvas for the preset circles
              image: >-
                data:image/svg+xml;utf8,<svg
                xmlns="http://www.w3.org/2000/svg" width="500" height="70"/>
              elements:
                - type: icon
                  icon: mdi:circle
                  style:
                    left: 10%
                    top: 50%
                    color: '#ff9a3c'
                    --mdc-icon-size: 46px
                  tap_action:
                    action: perform-action
                    perform_action: light.turn_on
                    target:
                      entity_id: light.aurora_lamp_base
                    data:
                      color_temp_kelvin: 2700
                - type: icon
                  icon: mdi:circle
                  style:
                    left: 30%
                    top: 50%
                    color: '#ffb36b'
                    --mdc-icon-size: 46px
                  tap_action:
                    action: perform-action
                    perform_action: light.turn_on
                    target:
                      entity_id: light.aurora_lamp_base
                    data:
                      color_temp_kelvin: 3000
                - type: icon
                  icon: mdi:circle
                  style:
                    left: 50%
                    top: 50%
                    color: '#ffd2a1'
                    --mdc-icon-size: 46px
                  tap_action:
                    action: perform-action
                    perform_action: light.turn_on
                    target:
                      entity_id: light.aurora_lamp_base
                    data:
                      color_temp_kelvin: 4000
                - type: icon
                  icon: mdi:circle
                  style:
                    left: 70%
                    top: 50%
                    color: '#ffe6cf'
                    --mdc-icon-size: 46px
                  tap_action:
                    action: perform-action
                    perform_action: light.turn_on
                    target:
                      entity_id: light.aurora_lamp_base
                    data:
                      color_temp_kelvin: 5000
                - type: icon
                  icon: mdi:circle
                  style:
                    left: 90%
                    top: 50%
                    color: '#f4f1ff'
                    --mdc-icon-size: 46px
                  tap_action:
                    action: perform-action
                    perform_action: light.turn_on
                    target:
                      entity_id: light.aurora_lamp_base
                    data:
                      color_temp_kelvin: 6500

        # ---- Projector ----
        - type: entities
          title: Projector
          entities:
            - entity: light.aurora_lamp_projector
              name: Projector
            - entity: select.aurora_lamp_projector_effect
              name: Effect
            - entity: number.aurora_lamp_projector_speed
              name: Speed
            - entity: switch.aurora_lamp_projector_rotation
              name: Rotation

        # ---- Dome ring ----
        - type: entities
          title: Dome ring
          entities:
            - entity: light.aurora_lamp_dome_ring
              name: Dome ring
            - entity: select.aurora_lamp_ring_effect
              name: Effect
            - entity: number.aurora_lamp_ring_speed
              name: Speed
```

{{% /details %}}

## Help wanted: the microphone

Since I haven't opened the lamp, I haven't been able to find the **microphone pin**. The music-note key on the remote (`5E`) is only logged for now. If anyone wants to help with this, I'm here. :)
