#!/usr/bin/env python3
# Flatten OrcaSlicer's Creality K2 Plus 0.6 / ASA system profiles (resolve "inherits") and apply the
# overrides for the mainline-Klipper port, so orca-slicer's CLI can slice without the GUI.
#   python flatten_profiles.py "<OrcaSlicer>/resources/profiles/Creality" <outdir>
import json, os, sys
ROOT, OUT = sys.argv[1], sys.argv[2]

def find(kind, name):
    for d, _, fs in os.walk(os.path.join(ROOT, kind)):
        if name + '.json' in fs:
            return os.path.join(d, name + '.json')
    raise SystemExit('profile not found: %s/%s' % (kind, name))

def load(kind, name):
    d = json.load(open(find(kind, name), encoding='utf-8'))
    if d.get('inherits'):
        base = load(kind, d['inherits'])
        base.update(d)
        d = base
    d.pop('inherits', None)
    return d

START = """; mainline K2 Plus start (config/printer.cfg macros)
SET_PRINT_STATS_INFO TOTAL_LAYER=[total_layer_count]
START_PRINT EXTRUDER_TEMP=[nozzle_temperature_initial_layer] BED_TEMP=[bed_temperature_initial_layer_single] CHAMBER_TEMP=[overall_chamber_temperature]
M83
G92 E0
G1 Z3 F600
G1 X5 Y20 F9000
G1 Z0.3 F600
G1 X5 Y170 E18 F1500
G1 X5.8 Y170 F3000
G1 X5.8 Y20 E18 F1500
G92 E0
G1 Z1 F600"""

m = load('machine', 'Creality K2 Plus 0.6 nozzle')
m.update({'machine_start_gcode': START, 'machine_end_gcode': 'END_PRINT', 'layer_change_gcode': 'SET_PRINT_STATS_INFO CURRENT_LAYER={layer_num + 1}\nTIMELAPSE_TAKE_FRAME',
          'change_filament_gcode': '', 'thumbnails': []})
p = load('process', '0.30mm Standard @Creality K2 Plus 0.6 nozzle')
# names and compatible_printers stay as shipped: the CLI's compatibility check uses them
# first print on the port: keep accelerations inside printer.cfg's bring-up limit (max_accel 5000)
for k, v in p.items():
    if k.endswith('acceleration') and isinstance(v, str) and v.replace('.', '').isdigit() and float(v) > 4000:
        p[k] = '4000'
p.update({'travel_speed': '250', 'initial_layer_speed': '40', 'initial_layer_infill_speed': '60'})
f = load('filament', 'Creality Generic ASA @K2-all')
f.update({
          'nozzle_temperature': ['260'], 'nozzle_temperature_initial_layer': ['260'],
          'hot_plate_temp': ['100'], 'hot_plate_temp_initial_layer': ['100'],
          'textured_plate_temp': ['100'], 'textured_plate_temp_initial_layer': ['100'],
          'cool_plate_temp': ['100'], 'cool_plate_temp_initial_layer': ['100'],
          'eng_plate_temp': ['100'], 'eng_plate_temp_initial_layer': ['100'],
          'chamber_temperature': ['50'], 'activate_chamber_temp_control': ['0']})
os.makedirs(OUT, exist_ok=True)
for n, d in (('machine', m), ('process', p), ('filament', f)):
    json.dump(d, open(os.path.join(OUT, n + '.json'), 'w', encoding='utf-8'), indent=1)
print('max volumetric', f.get('filament_max_volumetric_speed'), 'layer', p.get('layer_height'), 'outer wall speed', p.get('outer_wall_speed'), 'accel', p.get('default_acceleration'), 'travel', p.get('travel_speed'))
