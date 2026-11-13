# K2 Plus closed-loop motor board protocol (captured 2026-11-11)

Sources, all in `backups/`:
- `sniff_raw.txt` / `klippy_sniff_session.log`: warm klippy restart at 15:01:51 with `[k2_sniff]` loaded, then
  `MOTOR_STALL_MODE DATA=1`, `DATA=2`, `G28`, `MOTOR_CHECK_PROTECTION_AFTER_HOME DATA=11`, `MOTOR_CLEAR_ERR_WARN_CODE NUM=0 DATA=5`.
- `sniff_coldboot_raw.txt`: the first 90 s of the cold boot at 14:14 the same day, taken from klippy.log history.
  Stock klippy logs its own motor traffic, so this needed no sniffer.
- `motor_param_ids.txt`: 224 parameter ids with names, from stock `update_flash_param` log lines.

## 1. The transport is not what the README assumed

| Boards | Address | Transport | Seen as |
|---|---|---|---|
| X, Y, Z, Z1 driver boards | 0x81, 0x82, 0x83, 0x84 | **Host RS485, `/dev/ttyS5` @ 230400** (`[serial_485 serial485]` in box.cfg), driven by klippy's `Serial_485` thread | stock log lines `retries = N, cmd = ...` (tx) and `cmd_485_send_data_with_response params: ...` (rx) |
| Extruder driver board | 0x81 on its own bus | `nozzle_mcu` transparent UART: `transparent_send oid=%c write=%*s timeout_ms=%u` / `transparent_response oid=%c read=%*s` | K2SNIFF `qtx`/`qrx` lines |

- The **main MCU carries no motor-board UART traffic at all**. Only `nozzle_mcu` gets `config_transparent oid=1`.
  `MOTOR_STALL_MODE` produced zero commands on either MCU for X/Y.
- So `mcu/usart_transparent.c` on USART2 PB10/PB11 of the main MCU is not how this printer (HW 140, stock fw 022) talks to X/Y/Z/Z1.
- `k2_motor.py` has no host-serial bus. **It needs an RS485 (`/dev/ttyS5`) backend before the X/Y/Z/Z1 frames below can be sent.**
- The same RS485 line also carries the CFS/auto-address polling (`fe 05 00 a1 fe fe`, `01..04 03 00 a3`, all unanswered here with no CFS attached). Not motor related.
- Stock also probes address 0x85 on RS485 ("stepper:5") with three retries per frame and never gets a reply.

## 2. Frame format (both buses)

```
F7  ADDR  LEN  STATUS  CMD  DATA...  CRC
```

| Byte | Meaning |
|---|---|
| `F7` | header |
| `ADDR` | 0x81..0x84 board, 0xFF broadcast |
| `LEN` | number of bytes after it (STATUS + CMD + DATA + CRC). Total frame = LEN + 3 |
| `STATUS` | 0x00 in every captured frame, both directions |
| `CMD` | command, echoed in the reply |
| `DATA` | request: sub-command + arguments. Reply: payload |
| `CRC` | CRC-8, polynomial 0x07, init 0x00, no reflection, no final XOR, over `LEN..last DATA byte` (header and address excluded) |

CRC and length rule checked against **95 distinct full frames** (every RS485 reply and every nozzle-bus tx/rx in both captures): 95/95 match, no other CRC-8 variant tried (all 256 polynomials, init 00/FF, reflected or not, four byte ranges) fits.
Because the address is outside the CRC, the same request to different boards has the same CRC byte.

On RS485 the stock log prints tx frames without `F7` and CRC (`cmd = 0x81 0x4 0x0 0x11 0x1`). The wire frames below add them with the verified rule; replies are logged complete and have exactly that shape.

Values are little-endian. Parameters are float32, except id 0x0A which answered with 2 bytes.

## 3. Commands seen

| CMD | Request DATA | Reply DATA | Meaning (from stock log text) |
|---|---|---|---|
| 0x0E | `01` to 0xFF | none | broadcast before address query (see section 6) |
| 0x0E | `02` | own address | "get motor addr" |
| 0x12 | `02` | 8 bytes, differs per board, starts `cd ab` | per-board id (stock name `MOTOR_M_UUID`) |
| 0x11 | `01` / `02` | same byte echoed | "stall mode change" |
| 0x0C | `0B` | 8 zero bytes | status / error-warning read, used by `MOTOR_CHECK_PROTECTION_AFTER_HOME DATA=11` |
| 0x0C | `05` | **no reply** (stock waits ~55 ms, logs a timeout, carries on) | `MOTOR_CLEAR_ERR_WARN_CODE DATA=5` |
| 0x06 | `02 <id>` | value | read parameter |
| 0x06 | `01 <id> <float32>` | value echoed | write parameter (`MOTOR_SYS_PARAM ... DATA=1 ID=<id>`) |
| 0x06 | `03` | `01` | sent once per board after the parameter pass. Purpose not established |

## 4. What stock klippy does at start

Order at every klippy start (cold and warm are the same except for the writes):
1. Read 8 GPIOs on the main MCU with `query_gpio_status` (section 6).
2. `FF 0E 01` broadcast on RS485 and on the nozzle bus.
3. `0E 02` to 0x81..0x84 and nozzle 0x81; `12 02` to 0x81..0x84.
4. Stall mode 2 to 0x83, 0x84 (Z, Z1) and nozzle 0x81 (extruder). X/Y are not touched here.
5. `0C 0B` status read on all five, then `0C 05` clear on all five.
6. Read the same 8 GPIOs again.
7. Per board 0x81..0x84: read 15-16 parameters, **write the ones that differ from `motor_control.cfg`**, then `06 03`.

Parameters read, with the value found at power-on and what stock wrote (cold boot 14:14):

| id | name | 0x81 (X) | 0x82 (Y) | 0x83 (Z) | 0x84 (Z1) |
|---|---|---|---|---|---|
| 0x09 (9) | param_elec_offset (read only by stock) | 19.2404 | 330.29 | 19.7004 | 350.89 |
| 0x0a (10) | param_phase_order_invert (read only by stock) | int16 0 | int16 0 | int16 0 | int16 0 |
| 0x19 (25) | param_elec_offset_err_deg (read only by stock) | 3.73551 | 4.30649 | 3.98771 | 3.28477 |
| 0x46 (70) | controller_pos_loop_pid_param_kp | 300 → **100** | 300 | 300 → **100** | 300 → **100** |
| 0x56 (86) | controller_spd_loop_pid_param_kp | 0.028 | 0.028 | 0.028 → **0.035** | 0.028 → **0.035** |
| 0x57 (87) | controller_spd_loop_pid_param_ki | 6 | 6 | 6 → **2** | 6 → **2** |
| 0x66 (102) | controller_cur_loop_pid_param_kp | 2.5 | 2.5 | 2.5 | 2.5 |
| 0x67 (103) | controller_cur_loop_pid_param_ki | 200 | 200 | 200 | 200 |
| 0x74 (116) | controller_leso_param_b0k | 1 | 1 | 1 | 1 |
| 0x76 (118) | controller_leso_param_z3k | 0 | 0 | 0 | 0 |
| 0x77 (119) | controller_leso_param_wp | 4000 | 4000 | 4000 | 4000 |
| 0x78 (120) | controller_leso_param_ws | 4000 | 4000 | 4000 | 4000 |
| 0x79 (121) | controller_leso_param_wd | 400 | 400 | 400 | 400 |
| 0xbb (187) | protection_param_prt_track_max_err | 0.3 | 0.3 | 0.3 | 0.3 |
| 0xbc (188) | protection_param_prt_track_err_time | 0.01 → **0.1** | 0.01 → **0.1** | 0.01 → **0.1** | 0.01 → **0.1** |
| 0xe2 (226) | stall_pos_err_rad_for_slicer | empty reply | empty reply | not read | not read |

Every value matches `motor_control.cfg` after the writes (x/z/z1 pos kp 100, y 300; z/z1 spd kp 0.035, ki 2.0; track_err_time 0.1).

What this says about persistence:
- At power-on the boards came up with pos kp 300, spd kp 0.028 / ki 6, track_err_time 0.01 on every axis, and stock had to write 11 values.
- On the warm restart at 15:01 (boards not power-cycled) all reads already matched and stock wrote nothing.
- So these writes do not survive a power cycle, and a cold start must repeat them. That agrees with the brief.
- Stock decides by reading first. Only the 11 frames it actually sent were captured; writes for the other configurable ids were never on the wire.

## 5. Frames by phase (wire form)

### Stall mode 1 (`MOTOR_STALL_MODE DATA=1`)
| Bus | Frame | Reply |
|---|---|---|
| rs485 | `f7 81 04 00 11 01 1d` | `f7 81 04 00 11 01 1d` |
| rs485 | `f7 82 04 00 11 01 1d` | `f7 82 04 00 11 01 1d` |

### Stall mode 2 (`MOTOR_STALL_MODE DATA=2`)
| Bus | Frame | Reply |
|---|---|---|
| rs485 | `f7 81 04 00 11 02 14` | `f7 81 04 00 11 02 14` |
| rs485 | `f7 82 04 00 11 02 14` | `f7 82 04 00 11 02 14` |

Only X and Y are switched by the G-code. Z, Z1 and the extruder are set to mode 2 once at start.

### G28 (stock `sensorless.cfg` macro)
| When | Bus | Frame | Reply | Stock G-code |
|---|---|---|---|---|
| start | rs485 | `f7 81 04 00 11 01 1d`, `f7 82 04 00 11 01 1d` | echo | `MOTOR_STALL_MODE DATA=1` |
| start | rs485 | `f7 81 09 00 06 01 46 00 00 96 43 8f` | `f7 81 07 00 06 00 00 96 43 09` | `MOTOR_SYS_PARAM NUM=1 DATA=1 ID=70 PARAMS=300` (X pos kp 300 while homing) |
| end | rs485 | `f7 81 04 00 11 02 14`, `f7 82 04 00 11 02 14` | echo | `MOTOR_STALL_MODE DATA=2` |
| end | rs485 ×4, nozzle ×1 | `f7 8N 04 00 0c 0b 95` | `f7 8N 0b 00 0c 00 00 00 00 00 00 00 00 fb` | `MOTOR_CHECK_PROTECTION_AFTER_HOME DATA=11` |
| end | rs485 | `f7 81 09 00 06 01 46 00 00 c8 42 52` | `f7 81 07 00 06 00 00 c8 42 d4` | `MOTOR_SYS_PARAM ... PARAMS=100` (X pos kp back to 100) |

The rest of G28 on the MCUs is `prtouch` (`start/read/stop_prtouch_*`) and `query_z_align`: Z probing, not motor-board traffic.

### `MOTOR_CHECK_PROTECTION_AFTER_HOME DATA=11`
`0c 0b` to rs485 0x81, 0x82, 0x83, 0x84, then nozzle 0x81. All replied with 8 zero bytes.

### `MOTOR_CLEAR_ERR_WARN_CODE NUM=0 DATA=5`
`f7 8N 04 00 0c 05 bf` to rs485 0x81..0x84, then nozzle 0x81. **None reply**; that is normal on stock.

## 6. Address discovery and GPIO (captured 2026-11-11 16:11, power-cycled cold boot)

Sources: `sniff_coldboot_gpio.txt` (cold boot after a mains power cycle, sniffer logging digital-out commands for the eight dir/step pins) and `sniff_warm_gpio.txt` (warm klippy start at 16:08, same sequence).

- No GPIO command is interleaved with the stall, G28, check or clear frames. GPIO is only used around address discovery, at every klippy start (warm too).
- Stock gives each of the eight pins its own digital output object on the main MCU in addition to the stepper that owns it:
  `config_digital_out oid=14..21 pin=<pin> value=<v> default_value=<v> max_duration=0`, with `update_digital_out oid=N value=<v>` as the restart command. `<v>` is 0 for every pin except PB7, which is 1.
- The levels are then driven at run time with `queue_digital_out oid=%c clock=%u on_ticks=%u`, `on_ticks` 0 or 1.
- After each set, stock reads all eight pins back with `query_gpio_status oid=11 gpio_pin=<pin>` and logs `initial set_pin_io done` / `restore set_pin_io done`.

| Board | dir pin, level | step pin, level | Address |
|---|---|---|---|
| X | PB9 = 0 | PB10 = 0 | 0x81 |
| Y | PB7 = 1 | PB8 = 0 | 0x82 |
| Z | PB5 = 0 | PB6 = 1 | 0x83 |
| Z1 | PA1 = 1 | PB15 = 1 | 0x84 |

Address = 0x81 + dir + 2 × step. That the broadcast makes each board take its address from these inputs is still an inference: the capture shows the levels, the broadcast and the answers, not the boards' internals.

Exact order, cold boot (times relative to the pin set at 16:11:22.327):

| t (s) | Event |
|---|---|
| 0.00 | `queue_digital_out` ×8: PB9=0 PB10=0 PB7=1 PB8=0 PB5=0 PB6=1 PA1=1 PB15=1 |
| 0.33 | read back ×8: `0 0 1 0 0 1 1 1`, then "initial set_pin_io done" |
| 0.62 | RS485 broadcast `f7 ff 04 00 0e 01 89` (no reply expected) |
| 0.68 | same broadcast on the nozzle bus, 2000 ms timeout, empty reply |
| 3.36, 4.43, 5.50 | `0e 02` to 0x81, 0x82, 0x83: **no answer** (each spaced ~1.07 s; stock interleaves its `12 02` id reads, which time out after 1 s) |
| 5.62 | `0e 02` to 0x84: answered `84` |
| 5.63 | nozzle `0e 02` to 0x81: answered `81` |
| 6.67 | **second RS485 broadcast**, 1.05 s after the last query and 6.05 s after the first broadcast |
| 6.73 | second nozzle broadcast (2000 ms) |
| 8.91 – 9.14 | `0e 02` to 0x81, 0x82, 0x83, 0x84: all answer; nozzle 0x81 answers; "All motors are normal" |
| 9.19 – 9.23 | stall mode 2 to 0x83, 0x84, nozzle 0x81 |
| 9.24 – 9.32 | `0c 0b` status read ×5 |
| 9.33 – 9.85 | `0c 05` clear ×5 (no replies) |
| 9.86, 9.98, 10.10 | **pins released**: `queue_digital_out` ×8, all 0, sent three times about 120 ms apart |
| 10.44 | read back ×8: all 0, then "restore set_pin_io done" |
| 11.5 → | parameter pass (section 4) |

- Both cold boots seen (14:14 and 16:11) went the same way: after the first broadcast only 0x84 answered, after the second all four did. Both had exactly two broadcasts.
- Warm start (16:08): same steps, one broadcast, all four answered at the first query 2.31 s after it; pins released 3.27 s after the broadcast.
- Stock returns **all eight pins to 0**, dir pins included.
- The cold boot again wrote the same 11 parameter values as at 14:14.

## 7. RS485 echo test (2026-11-11 16:08, stock printer, klipper stopped)

`/dev/ttyS5` opened directly at 230400 8N1 with pyserial, `f7 81 04 00 0e 02 80` written, 200 ms read window, three runs:

| Run | Bytes back | Data |
|---|---|---|
| 1 | 7 | `f7 81 04 00 0e 81 00` |
| 2 | 7 | `f7 81 04 00 0e 81 00` |
| 3 | 7 | `f7 81 04 00 0e 81 00` |

**No echo**: only the board's 7-byte reply comes back, as one chunk about 27 ms after the write. This matches the stock device tree (uart5 on PB4/PB5, `uart5_type=2`, no DE/RTS GPIO; the transceiver switches direction by itself).

## 8. `k2_motor.py` and `config/printer.cfg`

On `klippy:connect` the module now does, in order:
1. **Address discovery.** Sets the eight pins with mainline's `set_digital_out pin=%u value=%c` (stock used per-pin `queue_digital_out` objects, which mainline cannot create on pins a stepper owns), waits `discovery_settle_ms` (600), broadcasts on RS485 and the nozzle bus, waits `discovery_wait_ms` (2300), queries `0e 02` per board, and repeats up to `discovery_rounds` (3) with `discovery_retry_ms` (1000) between rounds. Then it puts each step pin back to its stepper's rest level and each dir pin back to 0. Config error if a board never answers.
2. **Parameters.** For each `params_<bus>_<addr>` entry: `06 02` read, compare as float32 within 1e-6 relative, `06 01` write only if different, check the echoed value, then `06 03` to that board (always, as stock does). Ids outside `param_write_ids` are never written; a mismatch there is a config error.
3. **`seq_init`**: stall mode 2 to 0x83, 0x84 and nozzle 0x81.

Also: `rs485_echo: auto|true|false` (auto settles on the first reply that differs from its request), `noreply` and `zero` flags on sequence lines, and `homing_override` runs stall 1, `seq_home_begin`, home, stall 2, `seq_check_protection`, `seq_home_end`.

Differences from stock, on purpose or not yet closed:
- Stock holds the pins through stall mode 2, the status read and the clear, and releases them three times. The module releases them once, straight after discovery.
- Stock runs stall mode 2, `0c 0b` and `0c 05` before the parameter pass; the module runs parameters first and does not send `0c 0b` / `0c 05` at start.
- Dir pins are returned to 0 (as stock does) rather than left at the address level, because the MCU stepper code changes direction by toggling the pin from the level it configured. `discovery_restore_dir: False` turns that off.
- The module was tested off-printer only (`klippy/test_k2_motor.py`, simulated boards). It has not run under real mainline klippy or on the hardware. In particular, `set_digital_out` on a pin that a stepper already owns is untested on the real MCU.
- No parameters are configured for the extruder board: stock never read any from it in these captures.

## 9. First run on hardware (2026-11-11 16:43-16:55, mainline MCU firmware + mainline klippy)

Logs: `backups/mainline_test/`. Main MCU on mainline STM32F103 firmware, `config/test_main_only.cfg`, RS485 bus only.

- Echo auto-detection settled on "no echo" at the first address reply.
- Discovery: pins set with `set_digital_out`, one broadcast, 0x81/0x82/0x83/0x84 each answered `0E 02` with its own address in round 1. The boards had not lost power, so this matches stock's warm start; the cold-boot retry path has not run on hardware.
- Parameters: all 12 configured ids read on each board and matched, no writes sent, `06 03` → `01` on all four.
- Stall mode 2 to 0x83 and 0x84: echoed.
- `0C 0B` status after every move: 8 zero bytes, STATUS byte 0x00, except as below.
- **New observation, fault reporting:** after stepper_z1 was driven alone into the bottom stop, 0x84 answered `0C 0B` with `f7 84 0b 02 0c 00 01 00 00 00 00 00 00 f4`: frame STATUS byte 0x02 (always 0x00 before) and payload byte 1 = 0x01. It stayed set until `f7 84 04 00 0c 05 bf` (the stock clear frame) was sent; the next read was all zeros with STATUS 0x00. The meaning of code 0x01 is not established (a tracking-error or stall protection is consistent with the cause). `k2_motor.py`'s `zero` flag caught it and failed the sequence, as intended.
- Only frames from the stock capture were sent.

## Findings from the first mainline motion and print (2026-11-11)

- **Protection status (`0C 0B`)**: reply payload 8 bytes, all zero when healthy. `00 01 00 ...` seen in these cases:
  - Y board (0x82) after a stall-homing touch at 15 mm/s (the board pushed longer); cleared with `0C 05`.
  - X or Y board for a moment at a normal 25 mm/s stall touch. It is gone again by the time stock's own check runs after the stall-mode switch.
  - Z board 0x83 right as a lift from the bottom started, after the bed had fallen with the motors off (assumed to latch during the fall; not proven). A Z board with the flag set does not move.
  - Y board (0x82) once, about 2 s into the first travel move after a cold home, cause unknown. The next homes were fine.
- **`k2_motor.py` protection poll** (`protection_poll_s: 0.5`): a thread sends the rs485 `0C 0B` frames twice a second while any stepper is enabled; two consecutive non-zero answers shut klippy down. `MOTOR_POLL PAUSE=<s>` suspends it during X/Y stall homing. Polling during motion has caused no visible disturbance. It has not been shown to catch a real collision.
- **Clear-error (`0C 05`)** is not answered by the boards (stock waits ~55 ms and carries on). The homing override sends it before any stepper is enabled.
- **Stall homing**: single touch at 25 mm/s with travel acceleration 500 works; 15 mm/s is worse. Travel acceleration above ~5000 gives a hard stop sound; 5000 is used for bring-up.
- **Bed and Z motors**: the bed falls to the bottom whenever the Z motors are disabled. The two optical switches (PA15 = Z, PA8 = Z1, low when the bed is at the bottom) release within 5 mm of lift and are 349.68 mm below nozzle contact (cold).
- **Extruder board (0x81 on the nozzle MCU bus)**: extruded a 25-minute ASA print with the stock parameters; no protection events.
