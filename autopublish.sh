#!/bin/zsh
# Publish a tyDB TestFlight build when the iOS wrapper itself changes.
#
# The wrapper's only source is this repo (theo-schmit/tydb). The app shows the live site, so pushes to
# minco3/ThankYouEpicDB go live without a build and are not watched. A new commit on this repo's main
# triggers a build only if it touches a wrapper path (below) since the last published commit.
# Run every 5 min by launchd (com.estudio.tydb-autopublish).
#
#   autopublish.sh            normal run
#   autopublish.sh --dry-run  report what would happen; no build, upload or state change
#   touch .autopublish/paused to pause, rm it to resume
#
# State in .autopublish/ (gitignored): last-sha (commit of the last published build), seen-sha, failed-sha
# (a commit that failed once and is not retried), lock/. Log: ~/estudio/run/logs/tydb-autopublish.log
emulate -L zsh
setopt pipe_fail
E=$HOME/estudio; APP=${0:A:h}; S=$APP/.autopublish; LOG=$E/run/logs/tydb-autopublish.log
BUNDLE=com.theoschmit.estudio.tydb; EXTERNAL=Friends
WRAPPER=(Sources ShareExtension LiveActivity Config Resources project.yml Info.plist)   # what goes into the app; tests, docs and this script don't
dry=0; [[ $1 == --dry-run ]] && dry=1
mkdir -p $S $E/run/logs
log() { local l="$(date -Iseconds) $*"; print -r -- $l >> $LOG; [[ -t 1 ]] && print -r -- $l }
fail() { log "FAIL $*"; (( dry )) || estudio notify "tyDB autopublish FAILED: $*"; exit 1 }

[[ -e $S/paused ]] && { log "paused"; exit 0 }

# One run at a time. A lock left by a dead process is cleared.
if ! mkdir $S/lock 2>/dev/null; then
  pid=$(cat $S/lock/pid 2>/dev/null)
  if [[ -n $pid ]] && kill -0 $pid 2>/dev/null; then log "skip: run $pid still going"; exit 0; fi
  rm -rf $S/lock; mkdir $S/lock || exit 0
fi
print $$ > $S/lock/pid
trap 'rm -rf $S/lock; [[ -n $tmp ]] && rm -rf $tmp' EXIT

git -C $APP fetch -q origin main || { sleep 3; git -C $APP fetch -q origin main; } || { log "skip: git fetch of theo-schmit/tydb failed"; exit 0 }
sha=$(git -C $APP rev-parse origin/main)
last=$(cat $S/last-sha 2>/dev/null); failed=$(cat $S/failed-sha 2>/dev/null)
[[ -n $last ]] || fail "no .autopublish/last-sha: set it to the commit of the newest TestFlight build"
[[ $sha == $last || $sha == $failed ]] && { (( dry )) && log "dry run: origin/main ${sha[1,7]} is already published (or failed once)"; exit 0 }

changed=(${(f)"$(git -C $APP diff --name-only $last $sha -- $WRAPPER)"})
if (( ! $#changed )); then
  # Logged once per new commit, not every 5 min.
  [[ $(cat $S/seen-sha 2>/dev/null) == $sha ]] || { log "no wrapper change in ${last[1,7]}..${sha[1,7]}; nothing to build"; print $sha > $S/seen-sha }
  exit 0   # last-sha stays: it marks the last *published* wrapper, and diffs are always taken from it
fi

processing=$(node $E/bin/asc.mjs builds $BUNDLE 2>/dev/null | grep -c PROCESSING)
if (( processing )); then log "skip: a build is still processing (${sha[1,7]})"; exit 0; fi

subjects=$(git -C $APP log --format='%h %s' $last..$sha -- $WRAPPER | head -10)
notes="Wrapper change, theo-schmit/tydb ${sha[1,7]}:
$subjects"

if (( dry )); then
  log "dry run: wrapper changed ${last[1,7]}..${sha[1,7]} (${changed[*]}); would build ${sha[1,7]}, upload, add to Estudio + $EXTERNAL"
  print -r -- "--- What to Test ---"; print -r -- $notes
  exit 0
fi

# Build exactly that commit, not whatever is in the working tree.
tmp=$(mktemp -d /tmp/tydb-publish.XXXXXX)
git -C $APP archive $sha | tar -x -C $tmp || fail "could not export ${sha[1,7]}"
$tmp/scripts/gen-secrets.sh $tmp/Sources >/dev/null || fail "could not bake the Discord webhook (scripts/gen-secrets.sh); build not started"   # gitignored, so not in the archive
log "wrapper changed (${changed[*]}): shipping ${sha[1,7]}"
print $sha > $S/failed-sha   # until the upload succeeds: a broken commit is tried once, not every 5 min
out=$(estudio ship $tmp 2>&1); rc=$?
print -r -- $out >> $LOG
(( rc == 0 )) || fail "ship failed for ${sha[1,7]} (see $LOG)"
version=$(print -r -- $out | awk '/^uploaded /{print $3}' | tail -1)
[[ -n $version ]] || fail "no build number in ship output for ${sha[1,7]} (see $LOG)"
print $sha > $S/last-sha; rm -f $S/failed-sha   # uploaded: never upload this commit again
log "uploaded $version for ${sha[1,7]}"

pub=$(node $E/bin/asc.mjs publish $BUNDLE $version $notes $EXTERNAL 2>&1); prc=$?
print -r -- $pub >> $LOG
case $prc in
  0) log "published $version"; estudio notify "tyDB $version on TestFlight (wrapper ${sha[1,7]}). $(print -r -- $pub | tail -1)" ;;
  4) log "published $version internally; no external group $EXTERNAL"
     estudio notify "tyDB $version on TestFlight for Estudio (wrapper ${sha[1,7]}). External group \"$EXTERNAL\" doesn't exist yet, so friends don't have it." ;;
  *) fail "build $version uploaded but publishing failed: $(print -r -- $pub | tail -1)" ;;
esac
