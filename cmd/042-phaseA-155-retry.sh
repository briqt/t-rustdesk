set -x
source $HOME/w/src/lib/common.sh
client_stop
seed_peer_options
reboot_to_gdm
shot 042a-gdm-before
kbd_rec_start
client_start $W/client155 A2
sleep 30
hostshot 042b-client-at-gdm
shot 042b-gdm-after-autologin
vm 'grep -c KEYBOARD_KEY /root/kbd.log; echo "=== manual login starts" >> /root/kbd.log'
mon "sendkey esc"; sleep 2; mon "sendkey ret"; sleep 3
shot 042c-gdm-pw-prompt
typestr $OSPW; mon "sendkey ret"
vm 'sleep 2; echo "=== manual login typed" >> /root/kbd.log'
sleep 45
vm_state
shot 042d-after-login
hostshot 042d-client
sleep 20
shot 042e-desktop
hostshot 042e-client
collect_logs A2
grep -n "KEYBOARD_KEY\|===\|POINTER_BUTTON" $W/out/logs-A2/kbd.log | grep -v "event1 \|event2 \|event3 " | tail -60
grep -n "lock_after_session_end\|auto-login\|os-password" $HOME/.config/rustdesk/peers/127.0.0.1.toml
