# K2 Plus automatic belt tensioners: stock behaviour and the mainline port (2026-11-12)

Port: `klippy/extras/k2_belt.py`, config and `BELT_TENSION` macro in `config/printer.cfg`.
Nothing in this file has been sent to the printer yet.

## 1. What they are
- One tension module per belt: a small motor drives a slider that moves the idler, and a strain gauge
  measures the belt pull. Each has **its own small controller board** next to its belt, by the stepper
  driver boards (user photo 2026-11-12: board marked "X", 24 V input "V24 + -", one main QFN
  microcontroller, three cable connectors, an unpopulated 3-pin header). Frames to 0x21/0x22 reach this
  board's controller, not the closed-loop motor controllers; only the two stock `05` frames go to those.
- Wiring (user, 2026-11-12): the boards plug into **X-T and Y-T on the main MCU board**. Stock reaches them
  through `[serial_485 serial485]`, which this printer's stock `box.cfg` sets to `/dev/ttyS5` at 230400:
  the same host RS485 bus and speed as `k2_motor` (motor boards, CFS polling).
- They answer on the motor RS485 bus (`/dev/ttyS5`, owned by `k2_motor`): **0x21 = X belt (stock
  `mdlx`), 0x22 = Y belt (`mdly`)**. Their firmware ships in the stock image as
  `fw/F008/belt/bet0_023_C03-bet0_000_001.bin` (6560 bytes, separate from the 116 KB motor firmware).
- Stock config `[belt_mdl mdlx]` / `[belt_mdl mdly]`: `ch_max_dis 5` (mm), `ch_best_n 140` (N),
  `ch_best_error 0.15`.

## 2. Sources
- Creality's module, plain Python: `klippy/extras/belt_mdl.py` from the stock rootfs
  (WSL `~/k2_creality/klippy/extras/belt_mdl.py`). It builds every frame itself; `serial_485_wrapper.so`
  adds `F7` and the CRC, as for the motor boards (MOTOR_PROTOCOL.md section 2).
- **A real stock run, 2026-10-30 14:34:41-14:36:40**, logged by Creality's display app
  (`/mnt/UDISK/creality/userdata/log/master-server.log.4.gz` on the printer). It recorded every value
  the modules returned and the raw `MOTOR_CONTROL` frames stock sent to the motor boards.
- No wire capture of tensioner frames exists (stock klippy never ran them during our captures).

## 3. Protocol (same frame and CRC-8 as the motor boards; values big endian, unlike the motor boards)

| CMD | Request DATA | Reply DATA | Stock use |
|---|---|---|---|
| 0x00 | none | 4 bytes: hardware version (2), software version (2); stock run: `01 02 03 04` | `Get_version` |
| 0x02 | `03` | `03` + slider position (u32) + ADC at 140 N (i32) + ADC at 160 N (i32) | `Get_flash(3)` |
| 0x04 | `03` + those 12 bytes | echo | `write_flash`, after every set |
| 0x06 | none | strain gauge ADC, i32 | `get_adc` |
| 0x08 | dir (1 = tighten, 0 = loosen) + units (u32) | echo | `set_move`; stock then waits units x 13.2 ms |
| 0x05 to 0x81/0x82 | `02` / `01` | none | `MOTOR_CONTROL NUM=1/2 DATA=2/1`, around each belt run |

Wire frames (CRC by the verified rule; the address is outside the CRC, so 0x21 and 0x22 share it):

| Frame | Bytes |
|---|---|
| read version, X | `f7 21 03 00 00 bd` |
| read stored values, X | `f7 21 04 00 02 03 7b` |
| read strain gauge, X | `f7 21 03 00 06 af` |
| tighten 4 units, X | `f7 21 08 00 08 01 00 00 00 04 a9` |
| stock's write after the X run (position 523) | `f7 21 10 00 04 03 00 00 02 0b ff f9 f7 a2 ff f5 eb c8 c7` |
| MOTOR_CONTROL DATA=2 to X / Y board | `f7 81 04 00 05 02 17` / `f7 82 04 00 05 02 17` |
| MOTOR_CONTROL DATA=1 to X / Y board | `f7 81 04 00 05 01 1e` / `f7 82 04 00 05 01 1e` |

Not known: whether the tensioner replies carry the same CRC (stock never checked it; the port does and
prints the raw reply if not), what the reply STATUS byte means, what `05 02` / `05 01` do on the motor
boards, and the slider unit. Stored positions 512 and 2540 with a 5 mm module suggest 1 um per unit.

**Tension** = the straight line through (ADC1, 140 N) and (ADC2, 160 N). Check against the stock log:
X idl -395358, full -660536, ADC -345682 gives 136.2534 N (logged 136.25338); Y gives 123.1748 N
(logged 123.17483).

## 4. The stock run of 2026-10-30
| | X belt (0x21) | Y belt (0x22) |
|---|---|---|
| calibration ADC (140 / 160 N) | -395358 / -660536 | -898153 / -1008395 |
| before | 136.3 N, position 512 | 123.2 N, position 2540 |
| tightening | 4 tries: +4 +2 +1 +4 units | 13 tries: +11 +10 +9 +8 +5 +4 +2 +8 +8 +7 +5 +6 +6 |
| after | 137.2 N, position 523 (written) | 137.5 N, position 2629 (written) |

Each belt took about one minute, most of it the two belt runs (about 28 s each).
During the motors-off phase the bed fell onto the Z optos ("z1/z2 Photoelectric switch triggered", 14:35:43).

## 5. Stock algorithm
`BELT_TENSION`: home X/Y if needed, head to the CFS safe position X225 Y345, `M84`, then per belt
`BELT_MDL_INFO` + `BELT_MDL_SET MDL_N=140`.
`BELT_MDL_SET`: read stored values and fit the line, read the pull, then twice
{tighten until inside 140 N +-2 % (step size shrinks with every try, at most 200 tries; above the band
it stops, it never loosens); `MOTOR_CONTROL` 2 to both X/Y boards; 0.3 s; `FORCE_MOVE` stepper_x -200,
stepper_y +200, stepper_x +200, stepper_y -200 at 60 mm/s with no acceleration; `MOTOR_CONTROL` 1; `M84`},
tighten once more, write the stored values. On the head this is a diamond X125-325, Y145-345 starting and
ending at X225 Y345. Stock does not re-read the pull after a belt run unless it has to tighten.

## 6. The port (`k2_belt.py`)
Same frames, same commands (`BELT_MDL_INFO`, `BELT_MDL_TEST`, `BELT_MDL_SET`), same step schedule and band.
Differences, all on the safe side:
- `BELT_TENSION` runs `G28 X Y` before each belt: our homing lowers the bed to the optos first, so the
  motors-off phase cannot drop it more than its last few mm (all four motors share the PA9 enable).
- `BELT_MDL_SET` refuses unless X/Y/Z are homed and the bed is at Z >= 300, and moves the head to
  X225 Y345 itself before switching the motors off.
- Belt runs: X/Y stay on for all four moves (stock switched them off between moves), acceleration
  500 mm/s^2 instead of an instant start, protection-flag clear (`MOTOR_SEQ clear_err`) before
  energising, `MOTOR_CONTROL 1` sent even if a move fails. The protection poll stays on.
- The pull is re-read after each belt run.
- Guards stock does not have: stop above 175 N; at most 400 units per run; never past stored position
  4500; stop if 150 units of tightening raised the pull by less than 1 N; MDL_N limited to 100-160 N.
- The stored values are written only if the slider moved, only over the values the run started from
  (calibration bytes unchanged), and the echo must match. If the module already stores the new position,
  nothing is written.
- Not ported, never sent: `BELT_MDL_CALI` (rewrites the factory strain gauge calibration) and
  `BELT_MDL_MOVE` (absolute moves, can loosen).

Offline test (simulated modules seeded with the stock run's numbers): the step schedule reproduces stock's
logged moves exactly for both belts; X 136.3 -> 137.3 N, Y 123.2 -> 137.5 N; a slipping slider stops
after 150 units; an over-tight belt is left alone; the position limit stops before 4500. Only the frames
in section 3 were sent.

## 7. Steps on the printer
1. **Done 2026-11-12 17:32: deployed, `BELT_MDL_INFO` and `BELT_MDL_TEST` on both (read only, no motion).**
   Both modules answered every frame with a valid CRC and STATUS 00, in exactly the format of section 3:

   | Frame sent | Reply |
   |---|---|
   | `f7 21 03 00 00 bd` | `f7 21 07 00 00 01 02 03 04 f0` |
   | `f7 21 04 00 02 03 7b` | `f7 21 10 00 02 03 00 00 02 0b ff f9 f7 a2 ff f5 eb c8 97` |
   | `f7 21 03 00 06 af` | `f7 21 07 00 06 ff fa e9 8d 36` |
   | `f7 22 03 00 00 bd` | `f7 22 07 00 00 01 02 03 04 f0` |
   | `f7 22 04 00 02 03 7b` | `f7 22 10 00 02 03 00 00 0a 45 ff f2 4b 97 ff f0 9c f5 3b` |
   | `f7 22 03 00 06 af` | `f7 22 07 00 06 ff f3 63 72 cb` |

   | | X (0x21) | Y (0x22) |
   |---|---|---|
   | stored position | 523 = stock's write of 10-30 | 2629 = stock's write of 10-30 |
   | calibration ADC | -395358 / -660536 (unchanged) | -898153 / -1008395 (unchanged) |
   | tension | 135.3 N (10-30 after stock: 137.2) | 127.0 N (10-30 after stock: 137.5) |
   | stock check band 119-161 N | OK | OK |

   Both are below the `BELT_MDL_SET` band (137.2-142.8 N): a run would tighten X about 2 N and Y about 10 N.
2. **Done 2026-11-12 17:38: `BELT_TENSION AXES=X`, user watching, 1 min 40 s, no errors.**
   - Tries +7, +3, +2, +1 units: 136.27, 136.82, 136.82, 138.28 N (in band). After belt run 1: 137.7 N,
     after belt run 2: 137.6 N, no more tightening needed.
   - `clear_err`, `05 02` / `05 01` to 0x81/0x82 around both belt runs; no answer (as stock), no protection
     flag from the poll during the runs.
   - The module still stored 523 after the moves (it does not track its own position); the port wrote
     536 (`03 00 00 02 18` + calibration bytes unchanged), echo matched, read back 536.
   - **The reading depends on head position and motor state:** at the home corner with motors on, X read
     133.8 N both before and after the run, while at the stock measuring position (X225 Y345, motors off)
     it ended at 137.6 N. Stock's band only applies there. Fixed after this run: `BELT_MDL_SET` takes its
     first reading after parking (it had used the home-corner reading, so the first step was +7 instead of
     about +5), and `BELT_TENSION` ends with the new `BELT_CHECK` (home, park at X225 Y345, motors off,
     read both, home).
3. **Y, first try 2026-11-12 17:51: stopped.** 133.3 -> 137.2 N (+7 +7 +2 +1), belt run 1 fine, then 135.0 N,
   +5 echoed, and the next strain gauge read got no answer in 500 ms: the run stopped (motors off, no harm).
   The module answered again right after (135.0 N, so the +5 may not have happened). Cause: the port sent
   every frame once, while stock's RS485 layer retries up to 3 times. Fix: reads (00/02/06) are retried up
   to 3 times; moves and writes are never retried; 50 ms extra settle after each move. Offline test added
   (one lost read: run completes; one lost move echo: stops). **The 17-22 units of that try were not
   stored: Y's stored position under-counts by that much** (stored 2656, real about 2673-2678).
4. **Y, second try 17:54: done.** 134.7 N at the measuring position -> +6 +6 = 137.2 N; belt run 1 -> 136.3,
   +4 +3 +1 = 137.2; belt run 2 -> 136.5, +4 +3 = 137.3 N. +27 units, stored 2629 -> 2656, echo matched.
5. **`BELT_CHECK` right after (home, park X225 Y345, motors off): X 136.5 N, Y 133.4 N**, both inside stock's
   119-161 N check band. One read from Y needed a retry (no move before it).

Observations:
- The pull read at the measuring position is not fully repeatable: it drops about 1 N per belt run and
  1-4 N after X/Y homing (X 137.6 -> 136.5, Y 137.3 -> 133.4). Stock's +-2 % band is tighter than that and
  stock never re-reads after homing, so stock's own result would drift the same way. Repeating
  `BELT_TENSION` would ratchet the belts tighter each time; do not chase the band after homing.
- Y's module missed 2 replies in about 60 exchanges; X's none. Worth watching (wiring or termination).
