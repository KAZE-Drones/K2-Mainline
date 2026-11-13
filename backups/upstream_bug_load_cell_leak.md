# DRAFT, not submitted: load_cell_probe leaks a sample collector on every failed probing move

Target: Klipper mainline, `klippy/extras/load_cell_probe.py` (seen at commit `29d4ec2d6d840ee839333306003a400da186d41d`).

## Summary

When a load cell probing move ends with an error (for example "No trigger on probe after full
movement"), the `LoadCellSampleCollector` started just before the move is never stopped. It stays
registered as a load cell client and appends every sample to its list for as long as klippy runs.
Each failed probe adds one more collector. Memory grows without bound, full garbage collections get
slower and slower, and on a small host klippy ends in "Timer too close" or is killed by the kernel
OOM killer.

## Where

`LoadCellProbingMove.probing_move()`:

```python
        # start collector after tare samples are consumed
        collector = self._start_collector()
        # do homing move
        epos = phoming.probing_move(self._mcu_trigger_analog, pos, speed)
        return epos, collector
```

`_start_collector()` calls `collector.start_collecting(min_time=print_time)`, which sets
`is_started = True` with `max_time = inf` and `min_count = inf`. The collector is only stopped later
by the caller (`collect_until()` in the tapping move). If `phoming.probing_move()` raises, the caller
never receives the collector, nothing calls `_finish_collecting()`, and
`LoadCellSampleCollector._on_samples()` keeps returning `True`, so the load cell keeps the client and
the list keeps growing.

## How to reproduce

1. Any printer with `[load_cell_probe]`.
2. Make a probe fail without touching, e.g. start high above the bed with a short travel:
   `SET_KINEMATIC_POSITION Z=10` then `PROBE` with `position_min: -10` and the bed more than 20 mm away.
   Result: `No trigger on probe after full movement`.
3. Repeat a few times and watch the klippy process RSS (`grep VmRSS /proc/<pid>/status`).

## Observed (Creality K2 Plus host, Allwinner T113, 2 cores, 488 MB RAM, CS1237 at 640 samples/s)

- A Z-home routine that used 17 failed 20 mm probing hops before the bed was reached left 17
  collectors running.
- klippy RSS grew by about 165 KB/s (roughly 290 MB in 30 minutes).
- Before the OOM kill: `Reactor ... busy for 1.153 with GarbageCollection._handle_idle`, then
  `MCU 'mcu' shutdown: Timer too close`; in a later run a 10 s stall, a false
  `Heater extruder not heating at expected rate`, and
  `Out of memory: Killed process ... (python3) ... anon-rss:287336kB` in dmesg.
- With the change below, five failed probes left RSS flat (27.7 MB -> 28.0 MB over two minutes).

The link between the leak and the slow garbage collections is an inference from the timing, not
separately proven.

## Proposed fix

Stop the collector when the move fails:

```python
        collector = self._start_collector()
        try:
            epos = phoming.probing_move(self._mcu_trigger_analog, pos, speed)
        except Exception:
            collector._finish_collecting()
            raise
        return epos, collector
```

A cleaner variant would give `LoadCellSampleCollector` a public `stop_collecting()` and use it here.
`_pause_and_tare()` may need the same protection if `collect_min()` can raise after
`start_collecting()`; not checked.

## Not checked

- Whether the same leak exists on the current upstream master (only the commit above was read).
- Other error paths (trsync communication timeout, "Probe triggered prior to movement"): they go
  through the same `probing_move()` call, so the same fix should cover them, but only the
  "No trigger" path was tested.
