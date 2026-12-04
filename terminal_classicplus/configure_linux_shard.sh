#!/bin/bash
# Builds the Classic+ live shard configuration (prod domain, unifier + one mainland) on this VPS.
# Sources: ~/ryzomcore/patchman (crmepham/ryzom-shard-config, shard/core4-current),
#          ~/ryzomcore/build_server/bin (crmepham/ryzomcore, shard/merge-core4),
#          ~/ryzomcore/pipeline/shard (shard data from the Windows pipeline).
# Output:  ~/ryzomcore/pipeline/shard_live. Safe to rerun: keeps saves, logs and the DB password.
set -euo pipefail
ROOT=/home/ryzom/ryzomcore
BIN=$ROOT/build_server/bin
PM=$ROOT/patchman
SL=$ROOT/pipeline/shard_live
SHARD=$ROOT/pipeline/shard
PUBLIC_HOST=ryzom.mepham.uk

echo "== generate the prod domain cfgs (patchman depDevCfg)"
cd "$PM/terminal_classicplus"
rm -f log.log
"$BIN/ryzom_patchman_service" -C. -L. >/dev/null 2>&1 || true
if grep -q "ERR\|Abort" log.log; then grep "ERR\|Abort" log.log >&2; exit 1; fi
[ -f "$SL/start_mainland.ini" ] || { echo "generation failed, see $PM/terminal_classicplus/log.log" >&2; exit 1; }
cd "$SL"

echo "== live/: default service cfgs + the service data of pipeline/shard"
for dir in $(grep -rhoI '"\.\./live/service_[a-z_]*/' . --include=*.cfg | sed 's#"\.\./live/##; s#/$##' | sort -u); do
  mkdir -p "live/$dir"
  if [ -d "$SHARD/$dir" ]; then
    for f in "$SHARD/$dir"/*; do
      # the cfgs made below from default/ are written here, not linked (a write would go through the link
      # into pipeline/shard); a cfg of the data with no default, such as the EGS gameplay settings that
      # the leveldesign installs (entities_game_service_gameplay.cfg), is linked like the other data
      name=$(basename "$f")
      [[ "$name" == *.cfg && -f "$PM/default/$name" ]] || ln -sfn "$f" "live/$dir/$name"
    done
  fi
done
for inc in $(grep -rhoI '"\.\./live/service_[a-z_]*/[a-z_]*\.cfg"' . --include=*.cfg | tr -d '"' | sed 's#^\.\./live/##' | sort -u); do
  dir=${inc%%/*}; name=${inc#*/}
  [ -f "$PM/default/$name" ] || { echo "no default cfg for $inc" >&2; exit 1; }
  { cat "$PM/default/$name"; printf '\nPaths += {\n\t"%s",\n};\n' "$SL/live/$dir"; } > "live/$dir/$name"
done
# The game balance (scores, weapon damage, regeneration, XP) comes from the leveldesign: the EGS cfg includes
# entities_game_service_gameplay.cfg, which the classic leveldesign installs with classic's values. NeL only
# warns when an include is missing and the EGS would then run on the code defaults, so stop here instead.
EGS_DIR=live/service_entities_game_service
if [ -f "$EGS_DIR/entities_game_service.cfg" ] && grep -q '^#include "entities_game_service_gameplay.cfg"' "$EGS_DIR/entities_game_service.cfg"; then
  [ -f "$EGS_DIR/entities_game_service_gameplay.cfg" ] || { echo "no $EGS_DIR/entities_game_service_gameplay.cfg: install the shard data of the leveldesign" >&2; exit 1; }
  echo "EGS gameplay: $(grep -hoE '^(MinDamage|DamageStep|PhysicalCharacteristicsFactor|RegenDivisor)[[:space:]]*=[^;]*' "$EGS_DIR/entities_game_service_gameplay.cfg" | tr -s ' \t' ' ' | paste -sd, -)"
fi

echo "== directories the services write to"
mkdir -p local data_shard_mainland save_shard save_shard_bs save_shard_lgs incremental_backup rrd_graphs www certs

echo "== local.cfg"
cat > local.cfg <<EOF
// Machine overrides of the Classic+ VPS (written by configure_linux_shard.sh)
Paths += {
	"$SL/local",
	"$ROOT/code/ryzom/common/data_common",
	"$ROOT/code/ryzom/server/data_shard",
	"$ROOT/code/ryzom/common/data_leveldesign/leveldesign/world_editor_files",
EOF
# every data folder of the shard data, as the Windows shard has them all. There the raw leveldesign checkout also
# gives primitives.cfg, file_index.cfg and the primitives; here data_game_share and data_*_primitives do.
for d in data_common data_language data_leveldesign data_game_share data_www data_fyros data_tryker data_zorai \
         data_matis data_roots data_newbieland data_kitiniere data_corrupted_moor data_indoors data_pacs_prim; do
  [ -d "$SHARD/$d" ] || { echo "missing $SHARD/$d" >&2; exit 1; }
done
for p in cfg $(cd "$SHARD" && ls -d data_* | sort); do
  printf '\t"%s",\n' "$SHARD/$p" >> local.cfg
done
cat >> local.cfg <<EOF
};
RRDToolPath = "rrdtool";
NegFiltersWarning += {
	"already inserted from",
};
// QUIC: the Let's Encrypt certificate of $PUBLIC_HOST, copied here by the certbot deploy hook
QuicCertificate = "$SL/certs/fullchain.pem";
QuicPrivateKey = "$SL/certs/privkey.pem";
EOF

echo "== local_db.cfg (MariaDB user 'shard', password in rc_mysql_password.txt)"
umask 077
[ -s rc_mysql_password.txt ] || openssl rand -base64 24 | tr -d '/+=' > rc_mysql_password.txt
PW=$(cat rc_mysql_password.txt)
cat > local_db.cfg <<EOF
DBNelUser = "shard";
DBNelPass = "$PW";
DBRingUser = "shard";
DBRingPass = "$PW";
EOF
umask 022

echo "== QUIC certificate hook"
HOOK=/etc/letsencrypt/renewal-hooks/deploy/ryzom-quic.sh
sudo tee $HOOK >/dev/null <<EOF
#!/bin/sh
# Copy the $PUBLIC_HOST certificate where the frontend service (user ryzom) can read it
set -e
L=/etc/letsencrypt/live/$PUBLIC_HOST
D=$SL/certs
install -o ryzom -g ryzom -m 644 \$L/fullchain.pem \$D/fullchain.pem
install -o ryzom -g ryzom -m 600 \$L/privkey.pem \$D/privkey.pem
EOF
sudo chmod 755 $HOOK
sudo $HOOK

echo "== check"
grep -rnI --include=*.cfg --include=*.ini -e 'E:/' -e '\\\\' -e 'WindowStyle' -e '"dev"' . || echo "no Windows or dev references"
