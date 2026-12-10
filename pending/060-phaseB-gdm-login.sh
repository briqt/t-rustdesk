set -x
source $HOME/w/src/lib/common.sh
reboot_to_gdm
shot 060a-gdm-before
kbd_rec_start
client_start $W/clientpr B1
sleep 30
hostshot 060b-client-at-gdm
shot 060b-gdm-after-autologin
vm 'cat /root/kbd.log | grep -c KEYBOARD_KEY'
mon "sendkey esc"; sleep 2; mon "sendkey ret"; sleep 3
shot 060c-gdm-pw-prompt
vm 'echo "=== manual login starts" >> /root/kbd.log'
typestr $OSPW; mon "sendkey ret"
vm 'sleep 3; echo "=== manual login typed" >> /root/kbd.log'
sleep 45
vm_state
shot 060d-after-login
hostshot 060d-client
sleep 25
shot 060e-desktop
hostshot 060e-client
pgrep -a rustdesk
collect_logs B1
grep -n "KEYBOARD_KEY\|===" $W/out/logs-B1/kbd.log | tail -60
