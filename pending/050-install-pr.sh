set -x
source $HOME/w/src/lib/common.sh
cd $W
RUN=__RUN__
gh run download $RUN -R rustdesk/rustdesk -n rustdesk-1.5.5-x86_64.deb -D $W/debpr
sha256sum $W/debpr/*.deb
vmcp $W/debpr/rustdesk-1.5.5-x86_64.deb root@127.0.0.1:/root/rdpr.deb
vm 'dpkg -i /root/rdpr.deb > /tmp/dpkg-pr.log 2>&1; echo dpkg=$?; tail -2 /tmp/dpkg-pr.log'
# Report 1.5.6, so the PR client sends os_login as it will to a 1.5.6 release; the code is the PR's CI build.
vm 'systemctl stop rustdesk; sleep 2; python3 -c "
p=\"/usr/share/rustdesk/lib/librustdesk.so\"
b=open(p,\"rb\").read(); print(\"occurrences\", b.count(b\"1.5.5\")); open(p,\"wb\").write(b.replace(b\"1.5.5\", b\"1.5.6\"))
"; sha256sum /usr/share/rustdesk/lib/librustdesk.so; systemctl start rustdesk; sleep 8; systemctl is-active rustdesk'
vm_rd_setup
rm -rf $W/clientpr; dpkg-deb -x $W/debpr/rustdesk-1.5.5-x86_64.deb $W/clientpr
client_stop
mv $HOME/.local/share/logs/RustDesk $W/client-logs-A-old 2>/dev/null || true
seed_client_config
