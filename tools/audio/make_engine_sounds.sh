#!/bin/bash
# Cuts the engine loops of the Kurogane cars out of recordings of real engines and enters them in the vehicle files.
#   bash tools/audio/make_engine_sounds.sh <empty work directory>
# Sources (credits in the LICENSE.txt of each car):
#   m4   BMW M4: start, idle, revs, by Andreabarata, CC0            https://freesound.org/s/335345/
#   m3   BMW M3 on an airstrip, by ikbenraar, CC BY 4.0             https://freesound.org/s/415276/
#   s13  Nissan 200SX S13, SR20DET, by Adam Vrtílka, CC BY 3.0      https://commons.wikimedia.org/wiki/File:Nissan_200SX_(S13)_with_modified_exhaust_-_engine_and_exhaust_sound_(YouTube_QF3N_McYdwk).opus
#   v6   3.2 l V6 VTEC, exhaust, by EvanBoyerman, CC BY 4.0         https://freesound.org/s/754775/ and /754777/
# Put them there as m4.wav m3.wav s13.wav v6.wav v6idle.wav (16 bit, mono, 48 kHz).
set -e
here=$(cd "$(dirname "$0")" && pwd); cars=$here/../../godot_project/assets/vehicles; cd "$1"
g++ -O2 -std=c++17 "$here/engine_loops.cpp" -o engine_loops
loop(){ ./engine_loops loop "$1" "$2" "$3.wav" "${@:4}"; }
# In these recordings a straight six and a V6 are loudest at half the firing frequency: 3 "cylinders".
M4="155.9:158:1200:5600 158.9:160.75:1200:5600 161.5:163.55:1200:5600 163.8:165.95:1200:5600 181:182.1:1200:5600 182.2:183.6:1200:5600 183.9:186.1:1200:5600"
M3="4:6.1:1800:7800 6.5:9.75:1800:7800 9.95:13.65:1800:7800 13.9:15.35:1800:7800 78.4:84.2:1800:7800 84.5:88.8:1800:7800 66.3:69.65:1700:7800 70:72:1700:7800"
S13="57:59:900:6500 59.2:61:900:6500 63.4:66:900:6500 77.6:80.6:900:6500"
V6="1:7:1200:3200 7:11.4:2800:5600 12:16:3000:5600 16.5:22.4:2500:4600 23:29:2000:3000"
loop m4.wav 3 f82_750 750 5 any 0.12 58:72:650:850 &
loop m4.wav 3 f82_2000 2000 1.8 any 0.22 $M4 &
for r in 2900 3700; do loop m4.wav 3 f82_$r $r 1.8 any 0.14 $M4 & done; wait
loop m4.wav 3 e36_950 950 5 any 0.1 12:40:850:1100 &
for r in 2200 2900 3700 4500; do loop m3.wav 3 e36_$r $r 1.8 up 0.16 $M3 & done; wait
for r in 5400 6300 7000; do loop m3.wav 3 e36_$r $r 2 up 0.09 $M3 & done; wait
loop s13.wav 4 s13_1250 1250 5 any 0.09 46:56:1050:1450 &
loop s13.wav 4 s13_1750 1750 1.8 any 0.22 $S13 &
for r in 2300 3000 3800 4700; do loop s13.wav 4 s13_$r $r 1.8 any 0.16 $S13 & done; wait
loop v6idle.wav 6 k250_690 690 5 any 0.1 2:20:600:800 &
for r in 1600 2200 2900; do loop v6.wav 3 k250_$r $r 2.2 any 0.12 $V6 & done; wait
for r in 3500 4300 5000; do loop v6.wav 3 k250_$r $r 2.2 any 0.1 $V6 & done; wait
# The M4 was not held at higher revs: above that the M3 under load, made to sound like the M4 where both are known.
python3 -I "$here/match_eq.py" e36_3700.wav f82_3700.wav > eq.txt
for r in 4500 5400 6300 7000; do ffmpeg -v error -y -stream_loop 3 -i e36_$r.wav -af "$(cat eq.txt)" -c:a pcm_s16le long.wav
	n=$((($(stat -c %s e36_$r.wav) - 44) / 2)); ffmpeg -v error -y -i long.wav -af "atrim=start_sample=$n:end_sample=$((n * 2))" -bitexact -c:a pcm_s16le f82_$r.wav; done
align(){ local a=(); for r in "${@:3}"; do a+=($r $1_$r.wav); done; ./engine_loops align $2 "${a[@]}"; }
align f82 3 750 2000 2900 3700 4500 5400 6300 7000; align e36 3 950 2200 2900 3700 4500 5400 6300 7000
align s13 4 1250 1750 2300 3000 3800 4700; align k250 3 690 1600 2200 2900 3500 4300 5000
for f in f82_*.wav e36_*.wav s13_*.wav k250_*.wav; do
	c=kurogane_${f%%_*}; o=$cars/$c/sounds/${c}_engine_${f#*_}
	db=$(ffmpeg -hide_banner -i $f -af volumedetect -f null - 2>&1 | sed -n 's/.*mean_volume: \(.*\) dB/\1/p')
	n=$((($(stat -c %s $f) - 44) / 2)) # The second round, the limiter is in the swing then, and one sample more: Godot leaves the last out.
	ffmpeg -v error -y -stream_loop 2 -i $f -af "volume=$(awk "BEGIN{print -9.5-($db)}")dB,alimiter=limit=0.95:level=0:attack=1:release=20:latency=1,atrim=start_sample=$n:end_sample=$((n * 2 + 1))" -bitexact -c:a pcm_s16le $o
done
python3 -I "$here/set_engine_sounds.py" "$cars"
