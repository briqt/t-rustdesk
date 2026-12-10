source $HOME/w/src/lib/common.sh
find $HOME/.config/rustdesk -type f | while read f; do echo "== $f"; cat "$f"; echo; done
