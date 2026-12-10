set -x
source $HOME/w/src/lib/common.sh
vm_state
client_stop
sleep 15
vm_state
shot 070a-locked-after-session-end
kbd_rec_start
client_start $W/clientpr B2
sleep 35
vm_state
shot 070b-after-autologin
hostshot 070b-client
collect_logs B2
grep -n "KEYBOARD_KEY" $W/out/logs-B2/kbd.log | tail -40
