#!/bin/bash
# Jeeves in your own cloud, with one command (#946). Run it in your cloud's
# own browser shell, which is already signed in and has the tools, from this
# folder:
#
#   Google Cloud Shell:  bash install.sh gcp
#   AWS CloudShell:      bash install.sh aws
#
# Another household's Jeeves is the same command under another name, a
# machine, disk, tailnet name and keys of his own, sharing nothing:
#   JEEVES_NAME=jeeves-priya bash install.sh gcp
#
# Taking him down again, keeping his backups (H49, #1977): the same command and
# name with a second word,
#   bash install.sh gcp leave
#   bash install.sh aws leave
#   bash install.sh aws forget
# which stops his machine, keeps a last snapshot, and takes down what the
# installer made. Google Cloud also removes his disk, network, secrets and
# service account; AWS removes his stack, machine and the keys it held. His
# backup bucket and last snapshot stay until the separate forget command
# (bash install.sh gcp forget, or aws forget), which deletes them.
# Leave asks you to type his name first; forget asks for "forget" and his name.
#
# On Google Cloud, the button on ringforjeeves.com/install opens Cloud Shell in
# a copy of this folder with a guide beside it, which types the command naming
# the project picked in its panel: JEEVES_GCP_PROJECT=<project> bash install.sh gcp.
# Nothing is uploaded there: the licence is pasted at its question.
#
# Once this folder has a public home, the same through a pipe:
#   curl -fsSL <home>/install.sh | JEEVES_DEPLOY_BASE=<home> bash -s -- gcp
#
# Run it as often as you like. The cloud is the record: each step looks
# first, makes only what is missing, and after a failed call looks again, so
# a run cut off halfway is finished by the next. Nothing is kept in this
# shell, and his machine and disk, once made, are never made afresh.
#
# It asks for your Tailscale auth key at a prompt that does not show what you
# type; on a second run, Enter keeps the one already given. The image comes by
# one of two roads, which you choose and which are never swapped for one
# another if one fails:
#
#   your licence (#2302), the buyer's road:  JEEVES_LICENCE_FILE=~/me.jeeveslicence bash install.sh gcp
#     The machine asks the workshop's pass service for the image with the
#     certificate in your licence and a signature made on the machine; no
#     GitHub account is needed. The licence file is checked here first, and
#     goes to your own cloud account (Secret Manager on Google; a hidden
#     stack parameter on AWS, which the launch script then holds) and to no one else.
#   a GitHub pull token, the owner's road:  JEEVES_GHCR_TOKEN=ghp_… bash install.sh gcp
#     The image is pulled from GitHub's registry with a read-only token.
#
# The secrets reach the cloud on stdin or in a private file, never on a
# command line.
set -euo pipefail

CLOUD=${1:-}
# What is asked of it: set him up, leave, or forget what leave kept.
MODE=${2:-}
WAIT=${JEEVES_OWNER_WAIT_SECONDS:-900}
POLL=${JEEVES_POLL_SECONDS:-5}
NAME=${JEEVES_NAME:-jeeves}
IMAGE_TAG=${JEEVES_IMAGE_TAG:-one-click-deployment}
IMAGE="ghcr.io/nishkarsh/jeeves-daemon:$IMAGE_TAG"
# Where the boot script and template come from: a folder named outright,
# else the folder this script was run from, else a public home named outright.
HERE=$(cd "$(dirname "${BASH_SOURCE[0]:-.}")" 2>/dev/null && pwd || true)
FROM=${JEEVES_DEPLOY_FROM:-}
if [ -z "$FROM" ] && [ -n "$HERE" ] && [ -f "$HERE/cloud/jeeves-boot.sh" ]; then FROM=$HERE; fi
BASE=${JEEVES_DEPLOY_BASE:-}

# The alphabets (scripts/alphabets.mjs is their one definition; test/alphabets.test.ts holds
# each of these, the template's patterns and the daemon's own reading to it, string for string).
ok_ts_key() { [[ "$1" =~ ^tskey-[A-Za-z0-9-]+$ ]]; }
ok_pull_token() { [[ "$1" =~ ^[A-Za-z0-9_]+$ ]]; }
ok_ghcr_user() { [[ "$1" =~ ^[A-Za-z0-9-]+$ ]]; }
ok_ts_hostname() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,62}$ ]]; }
ok_timezone() { [[ "$1" =~ ^[A-Za-z0-9._:/+-]+$ ]]; }
ok_image_tag() { [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]]; }
ok_bucket() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]{1,52}[a-z0-9]$ && "$1" != *--* ]]; }
ok_plan() { case "$1" in micro_3_0|small_3_0) return 0 ;; esac; return 1; }

# Which road brings the image to a machine, in ONE place: a recorded fact about the machine
# (never an inference from which secrets happen to be stored), kept by a run that is given
# nothing, and changed only by an explicit input. Facts, each 0 or 1 but the recorded road:
#   recorded   the road written on the machine (its metadata, or its stack's ImageSource):
#              licence, ghcr, or anything else (nothing recorded)
#   held_lic   a licence is stored for him     held_gh   a GitHub pull token is stored
#   machine    a machine (or stack) of his stands
#   given_file JEEVES_LICENCE_FILE was given   given_token JEEVES_GHCR_TOKEN was given
#   answered   the licence's path was answered at the prompt
# Out: "ROAD STATUS" (STATUS: new, keep, or change), or an error word: both-given (two roads
# asked at once), lost-licence (he was made on the licence road and his licence is gone, and
# none is given), ambiguous (a machine that stands, nothing recorded, both secrets stored),
# or "road-fixed CURRENT" (the other road was asked for a machine that stands).
# The road of a machine that stands is never changed, in either direction: what was made on
# one road is kept on it, and the other is refused (make a new machine and restore the
# household into it). "change" is therefore only for a machine that does not yet stand, when
# an earlier run that was cut off left a secret of the road not now asked for; it is said out
# loud before anything is written.
# A machine with nothing recorded, and one secret stored, is on that secret's road; with
# none stored it is on the GitHub road, which every machine made before the road was
# recorded was on.
road_plan() { # recorded held_lic held_gh machine given_file given_token answered
  local recorded=$1 hl=$2 hg=$3 machine=$4 gf=$5 gt=$6 ans=$7 current="" want=""
  if [ "$gt" = 1 ] && { [ "$gf" = 1 ] || [ "$ans" = 1 ]; }; then echo both-given; return; fi
  case "$recorded" in licence|ghcr) ;; *) recorded="" ;; esac
  if [ "$gf" = 1 ] || [ "$ans" = 1 ]; then want=licence; elif [ "$gt" = 1 ]; then want=ghcr; fi
  if [ -n "$recorded" ]; then current=$recorded
  elif [ "$hl$hg" = 11 ]; then current=ambiguous
  elif [ "$hl" = 1 ]; then current=licence
  elif [ "$hg" = 1 ]; then current=ghcr
  elif [ "$machine" = 1 ]; then current=ghcr
  fi
  if [ -n "$want" ]; then
    if [ "$machine" = 1 ]; then
      if [ "$current" = ambiguous ]; then echo ambiguous
      elif [ "$current" = "$want" ]; then echo "$want keep"
      else echo "road-fixed $current"
      fi
    elif [ -z "$current" ] || [ "$current" = ambiguous ]; then echo "$want new"
    elif [ "$current" = "$want" ]; then echo "$want keep"
    else echo "$want change"
    fi
    return
  fi
  case "$current" in
    "") echo "ghcr new" ;;
    ambiguous) echo ambiguous ;;
    licence) if [ "$hl" = 1 ]; then echo "licence keep"; else echo lost-licence; fi ;;
    *) echo "ghcr keep" ;;
  esac
}
flag01() { if [ -n "$1" ]; then echo 1; else echo 0; fi; }
# What a plan that stops says, in its own words.
road_words() { # word [current asked]
  case "$1" in
    road-fixed) echo "he is on the $2 road, and this installer does not change the road of a machine that stands: you asked for the $3 road. Make a new machine on the road you want, and restore his household into it from his backup (journeys H49 and H50 describe moving a household). Nothing was changed." ;;
    both-given) echo "give a licence (JEEVES_LICENCE_FILE) or a GitHub pull token (JEEVES_GHCR_TOKEN), not both: they are two different roads to the image, and I will not choose for you." ;;
    lost-licence) echo "he was made on the licence road, but his licence is no longer in Secret Manager, and none was given now. Give it again (JEEVES_LICENCE_FILE=…). Nothing was changed." ;;
    ambiguous) echo "both a licence and a GitHub pull token are stored for him, and nothing records which road he is on, and I do not guess the road of a machine that stands. Delete the secret he is not on from Secret Manager ($NAME-ghcr-token, or $NAME-licence) and run this again. Nothing was changed." ;;
  esac
}

say() { printf '%s\n' "$*"; }
FAILING="set up"
[ "$MODE" != leave ] || FAILING="taken down"
[ "$MODE" != forget ] || FAILING="forgotten"
fail() { printf 'Jeeves cannot be %s: %s\n' "$FAILING" "$*" >&2; exit 1; }
nap() { sleep $(( $1 * POLL )); }

# A value written into a script the machine runs as root is quoted by this one
# function (test: licence-install.test.ts › shq), whatever it is believed to hold:
# in single quotes, each single quote in it closed, escaped and opened again, so that
# nothing in it, a $( ), a backtick, a newline, a space, is anything but its own letters.
shq() { # value
  local s=$1 q="'"
  printf "'%s'" "${s//$q/$q\\$q$q}"
}
# A value in a JSON string (the AWS parameter file), the same way: backslash and quote
# escaped, line breaks and tabs written as such, other control characters dropped.
json_str() { # value
  local s=$1
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  s=${s//$'\n'/\\n}
  s=${s//$'\r'/\\r}
  s=${s//$'\t'/\\t}
  s=${s//[[:cntrl:]]/}
  printf '%s' "$s"
}

case "$CLOUD" in
  gcp|aws) ;;
  *) fail "say which cloud: gcp or aws (e.g. bash install.sh gcp)." ;;
esac
case "$MODE" in
  ""|leave|forget) ;;
  *) fail "I do not know '$MODE'. After the cloud's name there may be nothing, to set him up, leave, to take him down, or forget, to delete what he kept (e.g. bash install.sh $CLOUD forget)." ;;
esac
# On Google Cloud his name is every name he is made under, so it must suit them
# all: small letters, digits and dashes, a letter first, and short enough that
# his service account (<name>-host, at most 30) can be made. On AWS no such
# bound is put on what the owner types: the name is tidied into a stem, a stack
# name and a machine name below, and the bounds apply to those.
if [ "$CLOUD" = gcp ]; then
  [[ "$NAME" =~ ^[a-z]([a-z0-9-]{0,23}[a-z0-9])?$ ]] && [ "${#NAME}" -ge 2 ] \
    || fail "his name may hold only small letters, digits and dashes, begin with a letter, end with neither a dash, and run from 2 to 25 characters (e.g. jeeves-priya)."
fi
ok_image_tag "$IMAGE_TAG" || fail "that image tag is not one I can read."
# How to run this again for this same household, said wherever a re-run is offered:
# with what the owner already said (his name, the licence's file, the pass
# service, and a word given about who else holds access), so a line copied as
# it stands carries on, and never asks again or takes another road. Never a
# secret: those are kept in the cloud, and a re-run given none keeps them.
LICENCE_GIVEN=${JEEVES_LICENCE_FILE:-}
said() { # value, written as typed when it holds nothing a shell would read, else quoted
  if [[ "$1" =~ ^[A-Za-z0-9_./~:@+-]+$ ]]; then printf '%s' "$1"; else shq "$1"; fi
}
again_line() {
  local pre=""
  [ "${JEEVES_BUCKET_READERS_OK:-}" != yes ] || pre="JEEVES_BUCKET_READERS_OK=yes "
  [ "$NAME" = jeeves ] || pre="${pre}JEEVES_NAME=$(said "$NAME") "
  # The project the guide beside Cloud Shell named: a run again must go to the
  # same one, whatever this shell is set to by then.
  [ -z "${JEEVES_GCP_PROJECT:-}" ] || [ "$CLOUD" != gcp ] || pre="${pre}JEEVES_GCP_PROJECT=$(said "$JEEVES_GCP_PROJECT") "
  [ -z "$LICENCE_GIVEN" ] || pre="${pre}JEEVES_LICENCE_FILE=$(said "$LICENCE_GIVEN") "
  [ -z "${JEEVES_PASS_URL:-}" ] || pre="${pre}JEEVES_PASS_URL=$(said "$JEEVES_PASS_URL") "
  AGAIN="${pre}bash install.sh $CLOUD"
  # To take him down again: his name and, when one was given by hand, his
  # stack's, and nothing else (the keys are not needed to leave). Without the
  # stack's name the command would look under the default and find nothing.
  local who=""
  [ "$NAME" = jeeves ] || who="JEEVES_NAME=$(said "$NAME") "
  [ -z "${JEEVES_GCP_PROJECT:-}" ] || [ "$CLOUD" != gcp ] || who="${who}JEEVES_GCP_PROJECT=$(said "$JEEVES_GCP_PROJECT") "
  [ -z "${JEEVES_STACK:-}" ] || who="${who}JEEVES_STACK=$(said "$JEEVES_STACK") "
  LEAVE_AGAIN="${who}bash install.sh $CLOUD leave"
  FORGET_AGAIN="${who}bash install.sh $CLOUD forget"
}
again_line

# A prompt read from the terminal even when this script arrives through a
# pipe; hidden for secrets. Without a terminal, the default is taken.
ask() { # $1 prompt, $2 default, $3 "secret"
  local answer=""
  if { : < /dev/tty; } 2>/dev/null; then
    if [ "${3:-}" = secret ]; then
      read -rsp "$1" answer < /dev/tty || true
      printf '\n' > /dev/tty
    else
      read -rp "$1" answer < /dev/tty || true
    fi
  fi
  printf '%s' "${answer:-$2}"
}

# The licence, asked for at the terminal (#946, Cloud Shell's button): the path
# of its file, or the file itself pasted, notes and all and however a mail
# client wrapped it, or its one line. It holds a key, so nothing of it is ever
# shown or left behind. The paste is read a character at a time with the
# terminal's echo off (Python's termios, as the shell's read cannot see a line
# that has no newline yet): a last line copied without its newline is read
# all the same, a blank line first is the paste's and not Enter alone, and
# before the terminal is given back, on every way out, whatever is still queued
# is thrown away, so none of it answers a later question or reaches the
# owner's shell prompt. Once licence text has come, a second's quiet after a
# newline ends the paste; without the newline it waits for Enter, and notes
# with no licence beneath them are waited on, for no longer than
# JEEVES_PASTE_WAIT_SECONDS either way. LIC_ANSWER is then the file to read (a
# pasted one written in this run's own folder, LIC_PASTED=1), or empty for
# Enter alone.
PASTE_READER=$(cat <<'PY'
import os, select, sys, termios

out, wait = sys.argv[1], int(sys.argv[2])
PROMPT = ("Your licence: paste the whole of its file here and press Enter, or give the file's path "
          "(not shown; Enter alone to use a GitHub pull token instead): ")

def lines(text):
    return text.replace("\r\n", "\n").replace("\r", "\n").split("\n")

def has_licence(text):
    return any(l.strip() and not l.strip().startswith("#") for l in lines(text))

def quiet(text):
    """How long a silence ends the paste, given what has come so far."""
    if not text.strip():
        return 1
    if has_licence(text):
        return 1 if text[-1] in "\r\n" else wait
    return wait

fd = os.open("/dev/tty", os.O_RDWR)
saved = termios.tcgetattr(fd)
got = bytearray()
try:
    mode = termios.tcgetattr(fd)
    mode[3] &= ~(termios.ICANON | termios.ECHO)
    mode[6][termios.VMIN] = 0
    mode[6][termios.VTIME] = 0
    termios.tcsetattr(fd, termios.TCSANOW, mode)
    os.write(fd, PROMPT.encode())
    select.select([fd], [], [])
    while True:
        ready, _, _ = select.select([fd], [], [], quiet(got.decode("utf-8", "replace")))
        if not ready:
            break
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        for b in chunk:
            if b in (8, 127):
                if got and got[-1] not in (10, 13):
                    got.pop()
            elif b != 4:
                got.append(b)
finally:
    termios.tcflush(fd, termios.TCIFLUSH)
    termios.tcsetattr(fd, termios.TCSANOW, saved)
    os.write(fd, b"\r\n")

text = got.decode("utf-8", "replace")
if not text.strip():
    print("none")
    sys.exit(0)
one = text.strip()
if "\n" not in one and "\r" not in one:
    path = os.path.expanduser(one)
    if os.path.isfile(path):
        print("path\t" + path)
        sys.exit(0)
fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    f.write(text)
print("pasted")
PY
)
ask_licence() { # $1 where a pasted licence is written
  local wait answer
  LIC_ANSWER=""
  LIC_PASTED=0
  { : < /dev/tty; } 2>/dev/null || return 0
  wait=${JEEVES_PASTE_WAIT_SECONDS:-30}
  [[ "$wait" =~ ^[1-9][0-9]*$ ]] || wait=30
  answer=$(python3 -I -c "$PASTE_READER" "$1" "$wait") || fail "your licence could not be read from the terminal. Run this again: $AGAIN"
  case "$answer" in
    none) ;;
    path$'\t'*) LIC_ANSWER=${answer#*$'\t'} ;;
    pasted)
      LIC_ANSWER=$1
      LIC_PASTED=1
      say "Your licence is received; it is looked at before anything is made."
      ;;
    *) fail "your licence could not be read from the terminal. Run this again: $AGAIN" ;;
  esac
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ERR="$TMP/err"

# The boot script and template, from where this folder lies (or its public home).
fetch() { # $1 path under the folder; prints where the copy is
  mkdir -p "$TMP/$(dirname "$1")"
  if [ -n "$FROM" ]; then
    cp "$FROM/$1" "$TMP/$1"
  elif [ -n "$BASE" ]; then
    curl -fsSL "$BASE/$1" -o "$TMP/$1" || fail "could not fetch $1 from $BASE."
  else
    fail "run this from the folder it came in (bash install.sh $CLOUD), or name its public home in JEEVES_DEPLOY_BASE."
  fi
  printf '%s' "$TMP/$1"
}

# The licence is looked at by the updater's own reading of it (the very code
# the machine will read it with, laid inside the boot script), so a licence
# that cannot work is found here, in plain words, before anything is made.
UPDATER=""
updater() { # the machine's updater, taken out of its boot script, once
  if [ -z "$UPDATER" ]; then
    local boot
    boot=$(fetch cloud/jeeves-boot.sh)
    UPDATER="$TMP/jeeves-update"
    awk '/<<.UPDATE.$/ {inside=1; next} /^UPDATE$/ {inside=0} inside' "$boot" > "$UPDATER"
    [ -s "$UPDATER" ] || fail "the boot script I was given holds no updater; fetch the newest of this folder and run this again."
    chmod 755 "$UPDATER"
  fi
}
IMAGE_HOME=""
SOURCE=ghcr
LICENCE_STR=""

# A key given outright is held to its form before anything is looked at.
key_ok() { ok_ts_key "$1" || fail "that is not a Tailscale auth key; it begins tskey-."; }
pull_ok() { [ -z "$1" ] || ok_pull_token "$1" || fail "that pull token has characters a GitHub token does not."; }
if [ -z "$MODE" ]; then
  [ -z "${JEEVES_TAILSCALE_KEY:-}" ] || key_ok "$JEEVES_TAILSCALE_KEY"
  pull_ok "${JEEVES_GHCR_TOKEN:-}"
fi

# The keys: asked for, or, when the cloud already holds them, kept on Enter.
ask_keys() { # $1 1 if a Tailscale key is already held, $2 1 if a pull token is, $3 1 if a licence is
  if [ "$1" = 1 ]; then
    TS_KEY=${JEEVES_TAILSCALE_KEY:-$(ask "Tailscale auth key (Enter to keep the one already given; not shown): " "" secret)}
  else
    TS_KEY=${JEEVES_TAILSCALE_KEY:-$(ask "Tailscale auth key (one-off, tagged tag:jeeves; not shown): " "" secret)}
    [ -n "$TS_KEY" ] || fail "a Tailscale auth key is needed for his first join (admin console, Settings, Keys)."
  fi
  [ -z "$TS_KEY" ] || key_ok "$TS_KEY"
  choose_source "$2" "${3:-0}"
  PULL=""
  if [ "$SOURCE" = ghcr ]; then
    local keep=""
    [ "$2" = 1 ] && keep="Enter to keep the one already given"
    PULL=${JEEVES_GHCR_TOKEN:-$(ask "Image pull token, while the image is private (${keep:-Enter to skip}; not shown): " "" secret)}
    pull_ok "$PULL"
  fi
}

# Which road brings the image: the licence's or a GitHub token's. Given outright
# by JEEVES_LICENCE_FILE or JEEVES_GHCR_TOKEN (never both: they are two roads),
# else asked, and on a second run the road already taken is kept. A road that
# fails is said, never swapped for the other.
RECORDED_ROAD=""
ROAD_MACHINE=0
# The refusals about the road of a machine that stands, before a key is asked for or a thing is made: the
# same plan choose_source will make, without its question.
road_guard() { # $1 1 if a pull token is held, $2 1 if a licence is
  local file=${JEEVES_LICENCE_FILE:-} token=${JEEVES_GHCR_TOKEN:-} plan
  plan=$(road_plan "$RECORDED_ROAD" "$2" "$1" "$ROAD_MACHINE" "$(flag01 "$file")" "$(flag01 "$token")" 0)
  case "${plan%% *}" in
    both-given|lost-licence|ambiguous) fail "$(road_words "${plan%% *}")" ;;
    road-fixed) fail "$(road_words road-fixed "${plan#* }" "$([ -n "$file" ] && echo licence || echo ghcr)")" ;;
  esac
}
choose_source() { # $1 1 if a pull token is already held, $2 1 if a licence is
  local file=${JEEVES_LICENCE_FILE:-} token=${JEEVES_GHCR_TOKEN:-} plan word road status from answered=0
  plan=$(road_plan "$RECORDED_ROAD" "$2" "$1" "$ROAD_MACHINE" "$(flag01 "$file")" "$(flag01 "$token")" 0)
  # Only a machine with no road yet, given nothing, is asked: a rerun is never asked what road he is on.
  if [ "$plan" = "ghcr new" ] && [ -z "$file$token" ] && [ -z "$RECORDED_ROAD" ] && [ "$1$2" = 00 ]; then
    ask_licence "$TMP/pasted.jeeveslicence"
    file=$LIC_ANSWER
    if [ -n "$file" ]; then answered=1; plan=$(road_plan "" 0 0 "$ROAD_MACHINE" 0 0 1); fi
  fi
  word=${plan%% *}
  case "$word" in
    both-given|lost-licence|ambiguous) fail "$(road_words "$word")" ;;
    road-fixed) fail "$(road_words road-fixed "${plan#* }" "$([ -n "$file" ] && echo licence || echo ghcr)")" ;;
  esac
  road=$word
  status=${plan#* }
  case "$status" in
    change)
      if [ "$road" = licence ]; then from=ghcr; else from=licence; fi
      say "He does not stand yet, and an earlier run that was cut off left the $from road's secret; you have asked for the $road road, so he is made on that one. What the $from road left in Secret Manager stays, unused, until you delete it."
      ;;
    keep) say "He is on the $road road, as he was made; I keep him there." ;;
  esac
  if [ "$road" = licence ]; then
    # A pasted licence lies in this run's own folder, gone when it ends: the line
    # to run again never names it (once kept, a run given none keeps it).
    if [ -n "$file" ]; then [ "${LIC_PASTED:-0}" = 1 ] || { LICENCE_GIVEN=$file; again_line; }; licence_road new; LICENCE_STR=$(bash "$UPDATER" read-licence "$file") || exit 1; else licence_road keep; fi
  fi
}
# The licence's road: the image's home, and a service with an address (said at
# once, with the other road pointed to, if there is none).
# The address is the one given now, else the one this machine was made with (its
# metadata), held to the strict alphabet either way. Keeping a road already taken
# needs no new address: a machine made before one was named, or on the workshop's
# own, is resumed as it is.
PASS_EFFECTIVE=""
RECORDED_PASS_URL=""
licence_road() { # keep|new
  local rc=0
  SOURCE=licence
  updater
  IMAGE_HOME=$(sed -n 's/^UPDATE_HOME=//p' "$UPDATER" | head -n 1)
  [[ "$IMAGE_HOME" =~ ^[a-z0-9][a-z0-9.-]*(/[a-z0-9._-]+)+$ ]] || fail "the boot script I was given names no image home I can read; fetch the newest of this folder and run this again."
  PASS_EFFECTIVE=${JEEVES_PASS_URL:-$RECORDED_PASS_URL}
  local normal
  normal=$(JEEVES_PASS_URL=$PASS_EFFECTIVE bash "$UPDATER" pass-url 2>"$TMP/pass.err") || rc=$?
  case "$rc" in
    0) [ -z "$PASS_EFFECTIVE" ] || PASS_EFFECTIVE=$normal ;;
    1) if [ "$1" = keep ]; then PASS_EFFECTIVE=""; else cat "$TMP/pass.err" >&2; exit 1; fi ;;
    *) cat "$TMP/pass.err" >&2; exit 1 ;;
  esac
  say "Jeeves will be fetched with your licence; no GitHub account is needed."
  # The terms, as a licence is taken (H02): the host's own words, held to them by licence-terms.test.ts.
  [ "$1" = keep ] || say "I am licensed to you, not sold. My software and my words, my personality included, may not be copied or passed on."
}

# The clock of the place his machine is made in, a better guess at his own
# than Greenwich's (#1616): Enter at the timezone question, as most press it,
# should not have his briefing come at one in the afternoon. A region not
# known here keeps UTC; the owner's phone may set his clock later either way.
region_tz() { # $1 a Google Cloud or AWS region
  case "$1" in
    us-central1|us-south1) echo America/Chicago ;;
    us-east1|us-east4|us-east5|us-east-1|us-east-2) echo America/New_York ;;
    us-west1|us-west2|us-west4|us-west-1|us-west-2) echo America/Los_Angeles ;;
    us-west3) echo America/Denver ;;
    northamerica-northeast1|northamerica-northeast2|ca-central-1) echo America/Toronto ;;
    northamerica-south1|mx-central-1) echo America/Mexico_City ;;
    ca-west-1) echo America/Edmonton ;;
    southamerica-east1|sa-east-1) echo America/Sao_Paulo ;;
    southamerica-west1) echo America/Santiago ;;
    europe-west2|eu-west-2) echo Europe/London ;;
    europe-west1) echo Europe/Brussels ;;
    europe-west3|europe-west10|eu-central-1) echo Europe/Berlin ;;
    europe-west4) echo Europe/Amsterdam ;;
    europe-west6|eu-central-2) echo Europe/Zurich ;;
    europe-west8|europe-west12|eu-south-1) echo Europe/Rome ;;
    europe-west9|eu-west-3) echo Europe/Paris ;;
    europe-southwest1|eu-south-2) echo Europe/Madrid ;;
    europe-north1) echo Europe/Helsinki ;;
    europe-north2|eu-north-1) echo Europe/Stockholm ;;
    europe-central2) echo Europe/Warsaw ;;
    eu-west-1) echo Europe/Dublin ;;
    me-west1|il-central-1) echo Asia/Jerusalem ;;
    me-central1) echo Asia/Qatar ;;
    me-central-1) echo Asia/Dubai ;;
    me-central2) echo Asia/Riyadh ;;
    me-south-1) echo Asia/Bahrain ;;
    africa-south1|af-south-1) echo Africa/Johannesburg ;;
    asia-south1|asia-south2|ap-south-1|ap-south-2) echo Asia/Kolkata ;;
    asia-southeast1|ap-southeast-1) echo Asia/Singapore ;;
    asia-southeast2|ap-southeast-3) echo Asia/Jakarta ;;
    ap-southeast-5) echo Asia/Kuala_Lumpur ;;
    ap-southeast-7) echo Asia/Bangkok ;;
    asia-east1) echo Asia/Taipei ;;
    asia-east2|ap-east-1) echo Asia/Hong_Kong ;;
    asia-northeast1|asia-northeast2|ap-northeast-1|ap-northeast-3) echo Asia/Tokyo ;;
    asia-northeast3|ap-northeast-2) echo Asia/Seoul ;;
    australia-southeast1|ap-southeast-2) echo Australia/Sydney ;;
    australia-southeast2|ap-southeast-4) echo Australia/Melbourne ;;
    *) echo UTC ;;
  esac
}

ask_settings() { # the defaults: $1 timezone, $2 pull account, $3 tailnet name; $4 non-empty if a pull token is held
  TZ_ANSWER=${JEEVES_TZ:-$(ask "Your timezone [$1]: " "$1")}
  ok_timezone "$TZ_ANSWER" || fail "that timezone is not one I can read, e.g. Asia/Kolkata."
  say "He will keep $TZ_ANSWER time; the owner's phone may change it later, in Orders."
  if [ -n "${JEEVES_GHCR_USER:-}" ]; then
    PULL_USER=$JEEVES_GHCR_USER
  elif [ -n "$PULL$4" ]; then
    PULL_USER=$(ask "GitHub account the pull token belongs to [$2]: " "$2")
  else
    PULL_USER=$2
  fi
  ok_ghcr_user "$PULL_USER" || fail "that GitHub account name is not one GitHub allows."
  TS_NAME=${JEEVES_TS_HOSTNAME:-$3}
  ok_ts_hostname "$TS_NAME" || fail "his tailnet name may hold only small letters, digits and dashes."
}

[ -n "$MODE" ] || say "Setting up Jeeves on $( [ "$CLOUD" = gcp ] && echo 'Google Cloud' || echo 'AWS Lightsail' )."

# ---------------------------------------------------------------- Google Cloud

# #1769 · Google stops a Free Trial project's machines at its end and deletes
# them a month later, archives and all. Google cannot be asked whether this
# project is on its trial without reaching into his billing, so he is told
# whatever the case, at every ending of a Google install.
trial_word() {
  say ""
  say "If this project runs on Google's Free Trial, upgrade it to a paid account before the trial ends,"
  say "or Google will stop Jeeves and, a month later, delete him. On the small machine he uses, that"
  say "usually costs very little: https://console.cloud.google.com/billing"
}

# His invitation drawn as a code the phone scans (#1464), above the link as
# text. The drawing is a nicety: if it cannot be had, or the window is too
# narrow to hold it, the link alone serves, as it always has.
invitation_code() {
  local qr drawing width cols
  qr=$( (fetch qr.py) 2>/dev/null ) || qr=""
  drawing=""
  [ -n "$qr" ] && drawing=$(python3 -I "$qr" "$1" 2>/dev/null) || drawing=""
  if [ -z "$drawing" ]; then
    say "open:"
    return 0
  fi
  # The first row alone, by expansion and a here-string: a pipe whose reader
  # leaves early (head, grep -q) kills its writer with SIGPIPE, and under
  # pipefail the install would end without a word, here at the invitation.
  width=$(python3 -I -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8").rstrip("\n")))' <<<"${drawing%%$'\n'*}")
  cols=${COLUMNS:-$(tput cols 2>/dev/null || echo 80)}
  [[ "$cols" =~ ^[0-9]+$ ]] || cols=80
  if [ "$width" -gt "$cols" ]; then
    say "Widen this window to see his invitation as a code the phone can scan; or open this on the phone:"
    return 0
  fi
  say ""
  printf '%s\n' "$drawing"
  say ""
  say "On your phone: open Jeeves, Scan the invitation. Tailscale must be on. Or open:"
}

# What installing and leaving on Google Cloud share: the project, gcloud made to
# speak of it quietly, and the look that says whether a thing is there.
gcp_begin() {
  PROJECT=${JEEVES_GCP_PROJECT:-$(gcloud config get-value project 2>/dev/null || true)}
  [ -n "$PROJECT" ] || fail "no Google Cloud project is chosen: gcloud config set project YOUR_PROJECT, then run this again."
  # The guide beside Cloud Shell writes in the project picked in its panel, or,
  # with none picked, a word of its own: only a project's ID is taken (an old
  # one may bear its organisation's domain first, as example.com:my-project).
  [[ "$PROJECT" =~ ^([a-z0-9.-]+:)?[a-z][a-z0-9-]{4,28}[a-z0-9]$ ]] \
    || fail "'$PROJECT' is not a Google Cloud project's ID. Pick the project in the guide's panel (or gcloud config set project YOUR_PROJECT), then run this again."
  # Cloud Shell opens a folder it was not told to trust without the owner's
  # Google sign-in; said here, before a call fails as if billing were off.
  [ -n "$(gcloud config get-value account 2>/dev/null || true)" ] \
    || fail "this shell is not signed in to Google, so nothing can be done in $PROJECT. Opened from the button on ringforjeeves.com, Cloud Shell was not told to trust the folder: open the button again and choose Trust, or run gcloud auth login here. Then run this again."
  [ -n "$MODE" ] || say "He is set up in the Google Cloud project $PROJECT."
  gc() { gcloud "$@" --project "$PROJECT" --quiet; }
  # What the installer writes on the things it makes (a secret's label, a network's and a
  # schedule's description), so that leaving can tell them from a namesake made by hand.
  MADE_BY="Made by the Jeeves installer for $NAME"
  # One field of a json file gcloud wrote, by its dotted path: its value, empty where the
  # thing says none. Anything that is not a plain word there, or cannot be read, returns 1:
  # "could not tell" is never "no".
  json_field() { # file, path
    python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        value = json.load(f)
    for step in sys.argv[2].split("."):
        if value is None:
            break
        if not isinstance(value, dict):
            raise ValueError
        value = value.get(step)
    if value is None:
        value = ""
    if not isinstance(value, str):
        raise ValueError
    print(value)
except (OSError, ValueError):
    sys.exit(1)' "$1" "$2" 2>/dev/null
  }

  # Whether a thing is there: yes, no, or (anything else) a refusal to guess.
  # A service just turned on takes a minute to be known everywhere: wait for it.
  present() {
    local n
    for n in 1 2 3 4 5 6; do
      if gc "$@" >/dev/null 2>"$ERR"; then return 0; fi
      if grep -qiE 'NOT_FOUND|not found|was not found|does not exist' "$ERR"; then return 1; fi
      grep -qiE 'SERVICE_DISABLED|has not been used|accessNotConfigured' "$ERR" || break
      nap "$n"
    done
    cat "$ERR" >&2
    fail "could not tell whether it is there ($*); nothing more was done."
  }
}

install_gcp() {
  gcp_begin

  # Make a thing unless it is there; after a failed call, look again.
  ensure() { # label, then the look's arguments, --, the making's arguments
    local label=$1 look=()
    shift
    while [ "$1" != -- ]; do look+=("$1"); shift; done
    shift
    ENSURE_MADE=0
    present "${look[@]}" && return 0
    say "  making his $label"
    gc "$@" >/dev/null 2>"$ERR" && { ENSURE_MADE=1; return 0; }
    cp "$ERR" "$ERR.made"
    present "${look[@]}" && return 0
    cat "$ERR.made" >&2
    fail "his $label could not be made. Once the error above is seen to, run this again: $AGAIN"
  }

  say "Turning on the Google Cloud services he needs…"
  gc services enable compute.googleapis.com secretmanager.googleapis.com iam.googleapis.com storage.googleapis.com >/dev/null \
    || fail "the services he needs could not be turned on in $PROJECT; is billing (or the Free Trial) set on it?"

  # Where things stand: his machine (in whichever zone it was made), his keys.
  ZONE=$(gc compute instances list --filter="name=$NAME" --format='value(name,zone.basename())' | awk -v n="$NAME" '$1 == n { print $2 }') \
    || fail "could not look for his machine in $PROJECT."
  ZONE=${ZONE%%$'\n'*}
  HAS_MACHINE=0
  if [ -n "$ZONE" ]; then
    HAS_MACHINE=1
    REGION=${ZONE%-*}
  else
    REGION=${JEEVES_GCP_REGION:-us-central1}
    ZONE=${JEEVES_GCP_ZONE:-$REGION-a}
  fi
  # His backup bucket: his name, and the end of the project's number, since
  # bucket names are shared by everyone on Google Cloud.
  NUMBER=$(gc projects describe "$PROJECT" --format='value(projectNumber)') && [ -n "$NUMBER" ] \
    || fail "could not read $PROJECT's number, which his backup bucket is named by."
  BUCKET="$NAME-backups-${NUMBER: -6}"
  TS_SECRET="$NAME-tailscale-key"
  GH_SECRET="$NAME-ghcr-token"
  LIC_SECRET="$NAME-licence"
  SA="$NAME-host@$PROJECT.iam.gserviceaccount.com"
  held() {
    present secrets describe "$1" || return 1
    [ -n "$(gc secrets versions list "$1" --filter=state:enabled --limit=1 --format='value(name)' 2>/dev/null)" ]
  }
  HAS_TS=0
  if held "$TS_SECRET"; then HAS_TS=1; fi
  HAS_GH=0
  if held "$GH_SECRET"; then HAS_GH=1; fi
  HAS_LIC=0
  if held "$LIC_SECRET"; then HAS_LIC=1; fi
  setting() { # what his machine was made with
    [ "$HAS_MACHINE" = 1 ] || return 0
    { gc compute instances describe "$NAME" --zone "$ZONE" --format=json 2>/dev/null || true; } | python3 -I -c '
import json, sys
try:
    items = json.load(sys.stdin).get("metadata", {}).get("items", [])
except ValueError:
    items = []
print(next((i.get("value", "") for i in items if i.get("key") == sys.argv[1]), ""))' "$1"
  }
  was_tz=$(setting jeeves-tz)
  was_boot=$(setting jeeves-boot-sha)
  was_user=$(setting jeeves-ghcr-user)
  was_name=$(setting jeeves-ts-hostname)
  RECORDED_PASS_URL=$(setting jeeves-pass-url)
  RECORDED_ROAD=$(setting jeeves-road)
  ROAD_MACHINE=$HAS_MACHINE
  if [ "$HAS_MACHINE" = 1 ]; then
    say "Jeeves \"$NAME\" is already here ($ZONE): what is missing is made, and nothing is made twice."
    say "(To set up another household's Jeeves instead: JEEVES_NAME=<a new name> bash install.sh gcp)"
  fi

  road_guard "$HAS_GH" "$HAS_LIC"
  ask_keys "$HAS_TS" "$HAS_GH" "$HAS_LIC"
  ask_settings "${was_tz:-$(region_tz "$REGION")}" "${was_user:-jeeves}" "${was_name:-$NAME}" "$( [ "$HAS_GH" = 1 ] && [ "$SOURCE" = ghcr ] && echo held || true)"

  # What his console has said: the boot script's words and his own.
  MARKS='jeeves://pair\?|My owner has joined me|has joined your tailnet|has not joined your tailnet|could not be fetched'
  console_now() { gc compute instances get-serial-port-output "$NAME" --zone "$ZONE" 2>/dev/null || true; }
  words() { console_now | grep -E "$MARKS" || true; }
  # Why his running machine should be brought round again, if at all.
  restart_reason() {
    # A console that could not be read says nothing either way: silence is
    # taken as a sign only when it was truly heard. And his updater's word that
    # a newer version could not be fetched is no first boot gone wrong; the
    # Jeeves he has stays on duty and tries again in ten minutes. Nor is
    # silence heard in a console that has filled: Google keeps only its last
    # megabyte, so a machine long on duty may have let its first words go.
    local changed=$1 last=$2 old_boot=$3 new_boot=$4 heard=$5 whole=$6
    if [ "$changed" = 1 ] && grep -qE 'has not joined your tailnet|could not be fetched' <<<"$last"; then
      echo "so that he takes up what you have just given"
    elif [[ "$last" == *"could not be fetched"* && "$last" != *"tries again in ten minutes"* ]]; then
      echo "so that his image is fetched again"
    elif [ "$heard" = 1 ] && [ "$whole" = 1 ] && [ -z "$last" ]; then
      echo "since his console does not say he came on duty"
    elif [ "$old_boot" != "$new_boot" ]; then
      echo "so that he takes up his newer boot script"
    fi
  }
  # The steps his boot script reports as it goes, in its own words: what the
  # owner is told while he waits, rather than fifteen minutes of silence. Only
  # the lines it writes to the console itself, which begin with its mark; the
  # guest agent's copy of the same words carries a prefix and would say each
  # step twice. A pointer to a terminal on the machine is cut, since on
  # Google's cloud he opens no door.
  steps_of() {
    printf '%s\n' "$1" | tr -d '\r' | grep -E '^\[jeeves-(boot|update)\] ' \
      | sed -E -e 's/^\[jeeves-(boot|update)\] //' -e 's/,? *[Aa]nd from a terminal here.*$//' -e 's/ *From a terminal here.*$//' || true
  }
  steps() { steps_of "$(console_now)"; }

  # Who can read what he keeps, and who can run code on his machine, is read
  # before anything is made, and said as it was read just now (a grant made
  # afterwards is not seen). He opens no door of his own: no ssh rule, no ingress
  # rule at all. The rule here is not "these roles can read" (a list of roles
  # will always miss one, a custom role above all) but "everyone is named": every
  # principal in the project's own access policy but the account running this,
  # his machine's account holding only what this installer gives it, and Google's
  # own service agents on their own agent roles, is named with its role, and
  # nothing is made without the owner's word, since the installer cannot take
  # away anyone's role. What is not seen is said: access granted above the
  # project, on a folder or the organisation, is not read.
  ACCOUNT=$(gcloud config get-value account 2>/dev/null || true)
  PROJECT_IAM="$TMP/project-iam.json"
  if [ -z "$ACCOUNT" ] || ! gc projects get-iam-policy "$PROJECT" --format=json >"$PROJECT_IAM" 2>/dev/null; then
    fail "I could not read who has access to $PROJECT (its access policy, or the account running this); nothing was made. Run this again as an owner of the project, signed in to gcloud."
  fi
  iam_principals() { # mode (project or resource), label, policy file: "who (role, label) | ..."; nothing for no one; UNREADABLE
    local mode=$1 label=$2 file=$3
    python3 -I -c '
import json, re, sys
account, policy, number, project, host, label, mode = sys.argv[1:8]
try:
    with open(policy) as f:
        iam = json.load(f)
except (OSError, ValueError):
    print("UNREADABLE")
    sys.exit(0)
bindings = iam.get("bindings") if isinstance(iam, dict) else None
if bindings is None and isinstance(iam, dict):
    bindings = []  # a policy with no bindings key has no direct grants
if not isinstance(bindings, list):
    print("UNREADABLE")
    sys.exit(0)
# Let by: the account running this; on the project, his machine account on
# exactly what the installer gives it (compute.viewer, to read his own
# firewall), and another household machine account holding only that; and
# Google own service agents, which no person can sign in as or act as, on a
# role named for an agent, in this project number. Nothing else.
installer = {"user:" + account.lower(), "serviceaccount:" + account.lower()}
given_to_host = {"roles/compute.viewer"}
# Google agent roles: roles/<service>.serviceAgent, and the narrower
# roles/<service>.<what>ServiceAgent (compute.instanceGroupManagerServiceAgent,
# which a fresh project gives its Google APIs account). Never a custom role.
agent_role = re.compile(r"roles/[a-z][A-Za-z0-9]*\.([a-z][A-Za-z0-9]*ServiceAgent|serviceAgent)")
# The Google APIs service agent, Google own, which no person can sign in as, act
# as, or hold a key for. Let by only on an agent role; on Editor, as older
# projects have it, it is named like anyone.
apis_agent = "serviceAccount:" + number + "@cloudservices.gserviceaccount.com"
agent = re.compile(r"serviceAccount:service-" + re.escape(number) + r"@([a-z0-9-]+)\.iam\.gserviceaccount\.com")
notes = {
    "serviceAccount:" + number + "-compute@developer.gserviceaccount.com":
        "the project default Compute Engine account, which a machine runs as unless it is given another",
    "serviceAccount:" + number + "@cloudservices.gserviceaccount.com":
        "the Google APIs service agent, through which Google services act on behalf of the project",
    "serviceAccount:" + project + "@appspot.gserviceaccount.com": "the App Engine default account",
}
found = []
roles_of = {}
for b in bindings:
    if not isinstance(b, dict) or not isinstance(b.get("role"), str) or not isinstance(b.get("members"), list) \
            or not all(isinstance(m, str) for m in b["members"]):
        print("UNREADABLE")
        sys.exit(0)
    for m in b["members"]:
        roles_of.setdefault(m, set()).add(b["role"])
# Another household machine account in this project: named <something>-host,
# holding exactly what this installer gives a machine, and nothing else.
other_host = re.compile(r"serviceAccount:[a-z][a-z0-9-]*-host@" + re.escape(project) + r"\.iam\.gserviceaccount\.com")
for b in bindings:
    role = b["role"]
    for m in b["members"]:
        if m.lower() in installer:
            continue
        why = ""
        if mode == "project":
            if other_host.fullmatch(m) and roles_of[m] == given_to_host:
                continue
            if m == "serviceAccount:" + host:
                if role in given_to_host:
                    continue
                why = "the host account can do more than add backups"
            else:
                g = agent.fullmatch(m)
                if g and g.group(1) != project and agent_role.fullmatch(role):
                    continue
                if m == apis_agent and agent_role.fullmatch(role):
                    continue
        why = why or notes.get(m, "")
        found.append(m + " (" + role + ", " + label + ("; " + why if why else "") + ")")
print(" | ".join(found))' "$ACCOUNT" "$file" "$NUMBER" "$PROJECT" "$SA" "$label" "$mode" \
      || echo UNREADABLE
  }
  join_found() { local out="" piece; for piece in "$@"; do [ -z "$piece" ] || out="${out:+$out | }$piece"; done; printf '%s' "$out"; }
  on_project=$(iam_principals project "on the project" "$PROJECT_IAM")
  on_machine=""
  # Every grant on his machine, once he stands, whatever the role, is named: a
  # role that can change his startup script or reset him runs code as root on
  # the machine that holds the household. None is told apart here; any might.
  if [ "$HAS_MACHINE" = 1 ]; then
    if gc compute instances get-iam-policy "$NAME" --zone "$ZONE" --format=json >"$TMP/instance-iam.json" 2>/dev/null; then
      on_machine=$(iam_principals resource "on his machine" "$TMP/instance-iam.json")
    else
      on_machine=UNREADABLE
    fi
  fi
  case "$on_project;$on_machine" in
    *UNREADABLE*)
      fail "I could not read who has access to his machine or his bucket (the project's or his machine's access policy); nothing was made. Run this again as an owner of the project, signed in to gcloud." ;;
  esac
  found=$(join_found "$on_project" "$on_machine")
  if [ -n "$found" ]; then
    [ "${JEEVES_BUCKET_READERS_OK:-}" = yes ] \
      || fail "besides the account running this, these hold access to $PROJECT, found just now: $found. I do not guess which roles can read what his backup bucket keeps or run code on his machine, for any role might (a custom one above all): each holder is named. His archives are sealed on his machine, with a key made from his twelve words, before they are copied to the bucket, so what a reader of the bucket could take is sealed files (their names, sizes and dates), not their contents. Access granted above the project, on a folder or the organisation, is not checked. Nothing was made. Two ways forward: remove their roles, or, knowing it, run this again as: JEEVES_BUCKET_READERS_OK=yes $AGAIN"
    READ_WORD="these others hold access that may let them read the sealed archives or run code on his machine, as you said: $found"
  elif [ "$HAS_MACHINE" = 1 ]; then
    READ_WORD="read just now, on the project and on his machine, no one but the account running this holds a role (Google's own service agents aside)"
  else
    READ_WORD="read just now, on the project no one but the account running this holds a role (Google's own service agents aside); his machine does not stand yet, so its own grants are not looked at"
  fi
  say "Who can read what his bucket keeps, or reach his machine: $READ_WORD."
  say "Access granted above the project, on a folder or the organisation, is not checked."
  # He is made with no ingress rule at all, and none standing on his network may
  # reach him: a custom network has none of its own, so any that stands was
  # opened by someone (an earlier version of this installer opened an ssh door,
  # named <name>-iap-ssh, which he no longer has).
  ingress_trouble() { # each ingress rule that reaches him, with the command to remove it; nothing if none
    local all="$TMP/firewall-rules.json" machine="$TMP/machine.json"
    if ! gc compute firewall-rules list --format=json >"$all" 2>/dev/null; then
      echo "its rules could not be read, so I cannot tell what is open to him"
      return 0
    fi
    # Where he stands and the tags he carries, once he stands: the rules of his
    # network, and a rule aimed at a tag he carries, reach him.
    if [ "$HAS_MACHINE" = 1 ] && ! gc compute instances describe "$NAME" --zone "$ZONE" --format=json >"$machine" 2>/dev/null; then
      echo "his machine could not be read, so I cannot tell what is open to him"
      return 0
    fi
    [ "$HAS_MACHINE" = 1 ] || machine=-
    python3 -I -c '
import json, sys
all_rules, net, host, machine, project, door = sys.argv[1:7]
def load(path):
    with open(path) as f:
        return json.load(f)
def base(url):
    return str(url).rsplit("/", 1)[-1]
def lists(rule, key):
    value = rule.get(key) or []
    return value if isinstance(value, list) else [str(value)]
def allows(rule):
    parts = []
    for entry in rule.get("allowed") or []:
        proto = str(entry.get("IPProtocol", "all")) if isinstance(entry, dict) else "all"
        ports = entry.get("ports") if isinstance(entry, dict) else None
        parts.append(proto + (":" + ",".join(map(str, ports)) if ports else ""))
    return ", ".join(parts)
trouble = []
nets = {net}
tags = set()
try:
    if machine != "-":
        box = load(machine)
        interfaces = box.get("networkInterfaces")
        if not isinstance(interfaces, list) or not interfaces:
            raise ValueError
        nets |= {base(i.get("network", "")) for i in interfaces}
        given = (box.get("tags") or {}).get("items") or []
        if not isinstance(given, list):
            raise ValueError
        tags = set(given)
    rules = load(all_rules)
    if not isinstance(rules, list):
        raise ValueError
    for r in rules:
        if not isinstance(r, dict) or base(r.get("network", "")) not in nets:
            continue
        if str(r.get("direction", "INGRESS")).upper() != "INGRESS" or r.get("disabled") is True:
            continue
        if not isinstance(r.get("allowed"), list) or not r["allowed"]:
            continue  # a rule that only denies lets nothing in
        if lists(r, "targetTags") and not set(lists(r, "targetTags")) & tags:
            continue  # aimed at a tag he does not carry
        accounts = lists(r, "targetServiceAccounts")
        if accounts and host not in accounts:
            continue
        name = str(r.get("name"))
        sources = ", ".join(lists(r, "sourceRanges") + lists(r, "sourceTags") + lists(r, "sourceServiceAccounts")) or "anywhere it names"
        note = "; it was left by an earlier run of this installer, which opened an ssh door that he no longer has" if name == door else ""
        trouble.append("the rule " + name + " lets " + allows(r) + " in from " + sources + note
                       + " (remove it with: gcloud compute firewall-rules delete " + name + " --project " + project + ")")
except (OSError, ValueError, AttributeError, TypeError):
    trouble = ["its rules could not be read, so I cannot tell what is open to him"]
print("; and ".join(trouble))' "$all" "$NAME-net" "$SA" "$machine" "$PROJECT" "$NAME-iap-ssh" \
      || echo "its rules could not be read, so I cannot tell what is open to him"
  }
  rules_trouble=$(ingress_trouble)
  [ -z "$rules_trouble" ] \
    || fail "$rules_trouble. Nothing was made: he is made with no ingress rule at all, and none is opened for him. Remove what is named, then run this again: $AGAIN"

  say "Making what is missing in $PROJECT ($ZONE)…"
  # The bucket first: a name held by another account is refused (it cannot be
  # described) before anything else is made. Private, and Google keeps what is
  # deleted for its 7 days.
  BUCKET_WAS=0
  if present storage buckets describe "gs://$BUCKET"; then BUCKET_WAS=1; fi
  ensure "backup bucket (gs://$BUCKET)" storage buckets describe "gs://$BUCKET" -- \
    storage buckets create "gs://$BUCKET" --location "$REGION" \
    --uniform-bucket-level-access --public-access-prevention
  # One made here has Google's convenience bindings taken off (the project's
  # Viewers, Editors and Owners are given the bucket's legacy roles at birth),
  # and its policy names only his machine, who adds to it, and the account
  # running this, who administers it. The project's own roles still reach it:
  # those holders are read and named above. Best effort: a binding that will
  # not come off is no weaker than it was, and is vetted below as any is.
  # The account running this is named administrator first, and only then are
  # the convenience bindings taken off: a project Owner reaches a bucket only
  # through its policy (roles/owner on the project is not enough), so taking
  # them off first locked the owner out of his own bucket on the first real
  # walk. If the naming will not take, the bindings stay, and the bucket is
  # vetted below as it stands.
  BUCKET_MADE=$ENSURE_MADE
  if [ "$BUCKET_WAS" = 0 ]; then
    # Only a bucket this run's own create call made is marked as made by me:
    # one taken up as it stood, or that appeared before the call, is never
    # marked, so leave will not mark it kept and forget never deletes it.
    if [ "$BUCKET_MADE" = 1 ]; then
      gc storage buckets update "gs://$BUCKET" --update-labels="jeeves-made=$NAME" >/dev/null 2>&1 \
        || say "  (I could not mark gs://$BUCKET as made by me, so forget will leave it alone; should he ever go, delete it by hand.)"
    fi
    case "$ACCOUNT" in *.gserviceaccount.com) KIND=serviceAccount ;; *) KIND=user ;; esac
    if gc storage buckets add-iam-policy-binding "gs://$BUCKET" --member "$KIND:$ACCOUNT" --role roles/storage.admin >/dev/null 2>&1; then
      for pair in "projectViewer:$PROJECT roles/storage.legacyBucketReader" \
        "projectEditor:$PROJECT roles/storage.legacyBucketOwner" "projectOwner:$PROJECT roles/storage.legacyBucketOwner"; do
        gc storage buckets remove-iam-policy-binding "gs://$BUCKET" --member "${pair% *}" --role "${pair#* }" >/dev/null 2>&1 || true
      done
    else
      say "  (I could not name you its administrator, so Google's own bindings for the project's owners, editors and viewers are left on it.)"
    fi
  fi
  # A bucket by this name may already stand, made by anyone: the name is a
  # guessable one. It is his own only if it is in this project and his
  # machine's region, refuses all public access, has uniform bucket-level
  # access, deletes nothing on a rule, and is read or changed by no one but the
  # project's own owners, editors and viewers and his machine (the work/personal
  # wall: a work account as reader of personal archives is the case to stop).
  # Anything short of that, or any answer that cannot be read, is refused
  # before his machine is let write to it or told it.
  bucket_trouble() { # what is wrong with the bucket named, said plainly; nothing if he may use it
    local described="$TMP/bucket.json" policy="$TMP/bucket-iam.json" raw="$TMP/bucket-raw.json"
    if ! gc storage buckets describe "gs://$BUCKET" --format=json >"$described" 2>/dev/null \
      || ! gc storage buckets get-iam-policy "gs://$BUCKET" --format=json >"$policy" 2>/dev/null; then
      echo "its settings could not be read, so I cannot tell that it is private"
      return 0
    fi
    # Current versions of Google's tool leave the project's number out of the
    # usual description. The raw one (the API's own, camelCase) still carries
    # it, so it is asked for only when the usual one does not. A raw description
    # that cannot be had leaves the number unknown, and so the bucket refused.
    printf '{}' >"$raw"
    if ! grep -Eq '"(project_number|projectNumber)"' "$described"; then
      gc storage buckets describe "gs://$BUCKET" --raw --format=json >"$raw" 2>/dev/null || printf '{}' >"$raw"
    fi
    local bucket_project
    bucket_project=$(bucket_project_number "$described" "$raw")
    python3 -I -c '
import json, sys
number, found, described, policy, region, project, host, account, rawpath = sys.argv[1:10]
def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None
bucket, iam, raw = load(described), load(policy), load(rawpath)
if not isinstance(bucket, dict) or not isinstance(iam, dict):
    print("its settings could not be read, so I cannot tell that it is private")
    sys.exit(0)
trouble = []
if str(found) != number:
    trouble.append("it is not in this project (or does not say which project it is in)")
place = str(bucket.get("location", "")).lower()
if not place:
    trouble.append("it does not say where it is kept")
elif place != region.lower():
    trouble.append("it is kept in " + place + ", not in " + region + " with his machine")
if str(bucket.get("public_access_prevention", "")).lower() != "enforced":
    trouble.append("it does not refuse public access")
if bucket.get("uniform_bucket_level_access") not in (True, "true", "True"):
    trouble.append("it does not have uniform bucket-level access on")
bindings = iam.get("bindings", [])
if not isinstance(bindings, list):
    print("its settings could not be read, so I cannot tell that it is private")
    sys.exit(0)
# Who may stand on its policy: his machine, only to add; the account running
# the installer; the convenience members of the project, only as the legacy
# roles they are given (those holders belong to the project, and are read and
# named from its own policy); and anyone at all who may only add to it (that
# reads nothing). Any other member on any other role, a custom one included,
# may read, list or change what is kept, and is named.
defaults = {"projectOwner:" + project, "projectEditor:" + project, "projectViewer:" + project}
legacy = {"roles/storage.legacyBucketOwner", "roles/storage.legacyBucketReader",
          "roles/storage.legacyObjectOwner", "roles/storage.legacyObjectReader"}
for b in bindings:
    if not isinstance(b, dict) or not isinstance(b.get("role"), str) or not isinstance(b.get("members"), list) \
            or not all(isinstance(m, str) for m in b["members"]):
        print("its settings could not be read, so I cannot tell that it is private")
        sys.exit(0)
    for m in b["members"]:
        if m in ("allUsers", "allAuthenticatedUsers"):
            trouble.append("it is open to everyone (" + m + " holds " + b["role"] + ")")
        elif m == "serviceAccount:" + host:
            if b["role"] != "roles/storage.objectCreator":
                trouble.append("his machine" + chr(39) + "s account holds " + b["role"] + " on it, but it is to add to it and nothing more (add-only)")
        elif m.lower() in ("user:" + account.lower(), "serviceAccount:" + account.lower()):
            continue
        elif m in defaults and b["role"] in legacy:
            continue
        elif b["role"] == "roles/storage.objectCreator":
            continue
        else:
            trouble.append(m + " holds " + b["role"] + " on it, which may read or change what it keeps")
lifecycle = bucket.get("lifecycle_config", bucket.get("lifecycle"))
rules = []
if lifecycle not in (None, {}, []):
    rules = lifecycle.get("rule", []) if isinstance(lifecycle, dict) else None
    if not isinstance(rules, list) or not all(isinstance(r, dict) and isinstance(r.get("action"), dict) for r in rules):
        print("its lifecycle rules could not be read, so I cannot tell that it deletes nothing")
        sys.exit(0)
if any(str(r["action"].get("type", "")).lower() == "delete" for r in rules):
    trouble.append("it deletes what it holds on a rule of its own")
print("; and ".join(trouble))' "$NUMBER" "$bucket_project" "$described" "$policy" "$REGION" "$PROJECT" "$SA" "$ACCOUNT" "$raw" \
      || echo "its settings could not be read, so I cannot tell that it is private"
  }
  trouble=$(bucket_trouble)
  [ -z "$trouble" ] \
    || fail "gs://$BUCKET already stands and $trouble; I will not send his backups there. Run this again under another name: JEEVES_NAME=<another name> bash install.sh gcp"
  ensure "network" compute networks describe "$NAME-net" -- \
    compute networks create "$NAME-net" --subnet-mode=custom --description "$MADE_BY"
  ensure "subnet" compute networks subnets describe "$NAME-subnet" --region "$REGION" -- \
    compute networks subnets create "$NAME-subnet" --network "$NAME-net" --region "$REGION" \
    --range 10.42.0.0/24 --enable-private-ip-google-access
  ensure "router" compute routers describe "$NAME-router" --region "$REGION" -- \
    compute routers create "$NAME-router" --network "$NAME-net" --region "$REGION"
  # His way out, without a public address of his own; nothing lets anything in.
  ensure "way out (Cloud NAT)" compute routers nats describe "$NAME-nat" --router "$NAME-router" --region "$REGION" -- \
    compute routers nats create "$NAME-nat" --router "$NAME-router" --region "$REGION" \
    --auto-allocate-nat-external-ips --nat-all-subnet-ip-ranges
  ensure "service account" iam service-accounts describe "$SA" -- \
    iam service-accounts create "$NAME-host" --display-name "Jeeves's host"

  # His secrets: given on stdin, a new version only when the value is new.
  CHANGED=0
  latest() { gc secrets versions access latest --secret "$1" 2>/dev/null || true; }
  put_secret() { # name, value (empty: keep what is held)
    ensure "secret $1" secrets describe "$1" -- secrets create "$1" --replication-policy=automatic --labels="jeeves-installer=$NAME"
    # A secret already standing from an install made before the label is marked now, that leaving
    # may know it for his, but only when his own service account was let read it by that install:
    # a name alone proves nothing. One that bears another household's label is never written into.
    local mark held
    gc secrets describe "$1" --format=json >"$TMP/secret.json" 2>"$ERR" \
      || { cat "$ERR" >&2; fail "the secret $1 could not be read. Run this again: $AGAIN"; }
    mark=$(json_field "$TMP/secret.json" labels.jeeves-installer) \
      || fail "the secret $1 could not be read, to tell whose it is. Run this again: $AGAIN"
    if [ -z "$mark" ]; then
      gc secrets get-iam-policy "$1" --format=json >"$TMP/secret-iam.json" 2>"$ERR" \
        || { cat "$ERR" >&2; fail "the secret $1 could not be read, to tell whose it is. Run this again: $AGAIN"; }
      held=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        bindings = json.load(f).get("bindings", [])
    print("yes" if any(b.get("role") == "roles/secretmanager.secretAccessor" and sys.argv[2] in b.get("members", []) for b in bindings) else "no")
except (OSError, ValueError, AttributeError, TypeError):
    print("UNREADABLE")' "$TMP/secret-iam.json" "serviceAccount:$SA" 2>/dev/null) || held=UNREADABLE
      [ "$held" != UNREADABLE ] \
        || fail "the secret $1 could not be read, to tell whose it is. Run this again: $AGAIN"
      [ "$held" = yes ] \
        || fail "the secret $1 already stands, unmarked, and was not made for him (his service account was never let read it); I will not write into it or mark it. Run this again under another name: JEEVES_NAME=<another name> bash install.sh gcp"
      gc secrets update "$1" --update-labels="jeeves-installer=$NAME" >/dev/null 2>"$ERR" \
        || { cat "$ERR" >&2; fail "the secret $1 could not be marked as his. Run this again: $AGAIN"; }
    elif [ "$mark" != "$NAME" ]; then
      fail "the secret $1 already stands and is marked as another household's ($mark); I will not write into it. Run this again under another name: JEEVES_NAME=<another name> bash install.sh gcp"
    fi
    [ -n "$2" ] || return 0
    [ "$(latest "$1")" = "$2" ] && return 0
    if ! printf '%s' "$2" | gc secrets versions add "$1" --data-file=- >/dev/null 2>"$ERR"; then
      [ "$(latest "$1")" = "$2" ] \
        || { cat "$ERR" >&2; fail "the secret $1 could not be kept. Run this again: $AGAIN"; }
    fi
    CHANGED=1
  }
  # His service account may read his own secrets and nothing else. A new
  # account takes a little while to be known everywhere, hence the patience.
  grant() {
    local n
    for n in 1 2 3 4 5 6; do
      gc secrets add-iam-policy-binding "$1" --member "serviceAccount:$SA" \
        --role roles/secretmanager.secretAccessor >/dev/null 2>"$ERR" && return 0
      nap "$n"
    done
    cat "$ERR" >&2
    fail "his service account could not be let read $1. Run this again: $AGAIN"
  }
  # His machine may add archives to his bucket, and nothing more.
  n=0
  until gc storage buckets add-iam-policy-binding "gs://$BUCKET" --member "serviceAccount:$SA" \
    --role roles/storage.objectCreator >/dev/null 2>"$ERR"; do
    n=$((n + 1))
    [ "$n" -lt 6 ] || { cat "$ERR" >&2; fail "his service account could not be let write to gs://$BUCKET. Run this again: $AGAIN"; }
    nap "$n"
  done
  # He may also look, never touch, at the machines of his own project, so
  # that he can read the firewall in force over him and tell his owner which
  # ports are open (Where I live). A grant that will not take is said and
  # passed over: he then answers "could not tell", never "safe".
  look_only() {
    local n
    for n in 1 2 3 4 5 6; do
      gc projects add-iam-policy-binding "$PROJECT" --member "serviceAccount:$SA" \
        --role roles/compute.viewer --condition=None >/dev/null 2>"$ERR" && return 0
      nap "$n"
    done
    cat "$ERR" >&2
    say "  he could not be let read his own firewall; his Where I live page will say it could not tell which ports are open"
    return 0
  }
  say "  letting him read, not change, his own machine's settings, so he can tell you which ports are open to him"
  look_only
  put_secret "$TS_SECRET" "$TS_KEY"
  grant "$TS_SECRET"
  GH_NAME=""
  LIC_NAME=""
  if [ "$SOURCE" = licence ]; then
    # His licence, key and all, stays in his own project's Secret Manager, read at
    # boot by his own service account; it is on no command line and in no file here.
    put_secret "$LIC_SECRET" "$LICENCE_STR"
    grant "$LIC_SECRET"
    LIC_NAME=$LIC_SECRET
  elif [ -n "$PULL" ] || [ "$HAS_GH" = 1 ]; then
    put_secret "$GH_SECRET" "$PULL"
    grant "$GH_SECRET"
    GH_NAME=$GH_SECRET
  fi
  LICENCE_STR=""

  ensure "daily snapshots" compute resource-policies describe "$NAME-daily" --region "$REGION" -- \
    compute resource-policies create snapshot-schedule "$NAME-daily" --region "$REGION" \
    --max-retention-days 7 --on-source-disk-delete keep-auto-snapshots --daily-schedule --start-time 03:00 \
    --description "$MADE_BY"

  # His startup script: the boot script, told what it needs. The keys stay
  # in Secret Manager, read by his own service account.
  BOOT=$(fetch cloud/jeeves-boot.sh)
  STARTUP="$TMP/startup.sh"
  {
    printf '#!/bin/bash\n'
    if [ "$SOURCE" = licence ]; then printf 'export JEEVES_IMAGE=%s\n' "$(shq "$IMAGE_HOME")"; else printf 'export JEEVES_IMAGE=%s\n' "$(shq "$IMAGE")"; fi
    printf 'export TS_HOSTNAME=%s\n' "$(shq "$TS_NAME")"
    printf 'export JEEVES_TZ=%s\n' "$(shq "$TZ_ANSWER")"
    printf 'export GHCR_USER=%s\n' "$(shq "$PULL_USER")"
    printf 'export JEEVES_SECRETS=gcp\n'
    printf 'export JEEVES_TS_SECRET=%s\n' "$(shq "$TS_SECRET")"
    printf 'export JEEVES_GHCR_SECRET=%s\n' "$(shq "$GH_NAME")"
    if [ "$SOURCE" = licence ]; then
      printf 'export JEEVES_IMAGE_SOURCE=licence\n'
      printf 'export JEEVES_LICENCE_SECRET=%s\n' "$(shq "$LIC_NAME")"
      printf 'export JEEVES_PASS_URL=%s\n' "$(shq "$PASS_EFFECTIVE")"
    fi
    printf 'export JEEVES_BACKUP_BUCKET=%s\n' "$(shq "gs://$BUCKET/jeeves")"
    cat "$BOOT"
  } > "$STARTUP"
  # The serial console is read for his invitation, never opened for typing;
  # his logs stay on his machine.
  META="serial-port-enable=FALSE,enable-oslogin=TRUE,google-logging-enabled=FALSE"
  # The boot script's fingerprint: a running machine takes up a changed one by a restart.
  BOOT_SHA=$({ sha256sum "$STARTUP" 2>/dev/null || shasum -a 256 "$STARTUP"; } | cut -d' ' -f1)
  META="$META,jeeves-tz=$TZ_ANSWER,jeeves-ghcr-user=$PULL_USER,jeeves-ts-hostname=$TS_NAME,jeeves-boot-sha=$BOOT_SHA"
  # The service's address he was made with (not a secret, and made of letters that cannot split this list), so a
  # run from a fresh shell with nothing given resumes him on the same one.
  [ "$SOURCE" != licence ] || META="$META,jeeves-pass-url=$PASS_EFFECTIVE"
  # The road he is on, written on him: a rerun given nothing keeps it, and only an explicit input changes it.
  META="$META,jeeves-road=$SOURCE"

  SINCE=0
  STEPS_SINCE=0
  if [ "$HAS_MACHINE" = 1 ]; then
    # A machine already standing has told its old boots; those are history.
    STEPS_SINCE=$(steps | wc -l)
    gc compute instances add-metadata "$NAME" --zone "$ZONE" \
      --metadata-from-file "startup-script=$STARTUP" --metadata "$META" >/dev/null \
      || fail "his machine's settings could not be brought up to date. Run this again: $AGAIN"
    # His disk outlives his machine, however the machine was first made.
    gc compute instances set-disk-auto-delete "$NAME" --zone "$ZONE" --no-auto-delete --disk "$NAME" >/dev/null \
      || fail "his disk could not be kept apart from his machine. Run this again: $AGAIN"
    status=$(gc compute instances describe "$NAME" --zone "$ZONE" --format='value(status)') \
      || fail "could not tell how his machine is."
    if console_seen=$(gc compute instances get-serial-port-output "$NAME" --zone "$ZONE" 2>/dev/null); then heard=1; else heard=0; fi
    last=$( { printf '%s\n' "$console_seen" | grep -E "$MARKS" || true; } | tail -n1)
    # Google keeps the last 1 MiB of a console; well short of that, nothing has
    # yet been let go, and his first words are still there to be read.
    whole=0
    if [ "$(printf '%s' "$console_seen" | wc -c)" -lt 900000 ]; then whole=1; fi
    case "$status" in
      TERMINATED|STOPPED)
        SINCE=$(words | wc -l)
        STEPS_SINCE=$(steps | wc -l)
        say "His machine was stopped; starting it."
        gc compute instances start "$NAME" --zone "$ZONE" >/dev/null || fail "his machine could not be started."
        ;;
      SUSPENDED)
        SINCE=$(words | wc -l)
        STEPS_SINCE=$(steps | wc -l)
        say "His machine was suspended; resuming it."
        gc compute instances resume "$NAME" --zone "$ZONE" >/dev/null || fail "his machine could not be resumed."
        ;;
      RUNNING)
        # A machine still waiting for his image or first word gets another boot.
        why=$(restart_reason "$CHANGED" "$last" "$was_boot" "$BOOT_SHA" "$heard" "$whole")
        if [ -n "$why" ]; then
          SINCE=$(words | wc -l)
          STEPS_SINCE=$(steps | wc -l)
          say "Restarting his machine, $why. His household is kept."
          gc compute instances reset "$NAME" --zone "$ZONE" >/dev/null || fail "his machine could not be restarted."
        fi
        ;;
    esac
  else
    # A disk kept from an earlier machine holds his memory: he is made on it.
    if present compute disks describe "$NAME" --zone "$ZONE"; then
      say "  his disk is already here, his memory on it; making his machine on it"
      disk=(--disk "name=$NAME,boot=yes,auto-delete=no")
    else
      say "  making his machine"
      disk=(--image-family debian-12 --image-project debian-cloud --boot-disk-type pd-standard
        --boot-disk-size 30GB --no-boot-disk-auto-delete)
    fi
    if ! gc compute instances create "$NAME" --zone "$ZONE" --machine-type "${JEEVES_MACHINE_TYPE:-e2-micro}" \
      --subnet "$NAME-subnet" --no-address "${disk[@]}" \
      --service-account "$SA" --scopes cloud-platform \
      --shielded-secure-boot --shielded-vtpm --shielded-integrity-monitoring \
      --metadata-from-file "startup-script=$STARTUP" --metadata "$META" >/dev/null 2>"$ERR"; then
      cp "$ERR" "$ERR.made"
      present compute instances describe "$NAME" --zone "$ZONE" \
        || { cat "$ERR.made" >&2; fail "his machine could not be made. Once the error above is seen to, run this again: $AGAIN"; }
    fi
  fi

  # His disk, snapshotted daily.
  policies=$(gc compute disks describe "$NAME" --zone "$ZONE" --format='value(resourcePolicies)') \
    || fail "could not look at his disk."
  if ! grep -q "$NAME-daily" <<<"$policies"; then
    if ! gc compute disks add-resource-policies "$NAME" --zone "$ZONE" --resource-policies "$NAME-daily" >/dev/null 2>"$ERR"; then
      cp "$ERR" "$ERR.made"
      looked=$(gc compute disks describe "$NAME" --zone "$ZONE" --format='value(resourcePolicies)' 2>/dev/null || true)
      grep -q "$NAME-daily" <<<"$looked" \
        || { cat "$ERR.made" >&2; fail "his daily snapshots could not be set. Run this again: $AGAIN"; }
    fi
  fi

  # His backups are armed from the owner's phone, never from a shell on him: he
  # opens no ssh door. The phrase is shown there once and typed back, never kept
  # by this script. iPhone and Android carry the same page.
  backups_word() {
    say ""
    say "His backups go to gs://$BUCKET once they are armed. Arm them from your phone, iPhone or Android: Jeeves › Orders › Safekeeping › Arm backups… (twelve words, shown once, typed back)."
    say ""
  }

  # What he says: an invitation, an owner already joined, or what went wrong.
  say "His machine is up. Waiting for him to join your tailnet and offer his owner invitation…"
  tries=1
  if [ "$POLL" -gt 0 ]; then tries=$(( WAIT / POLL )); fi
  [ "$tries" -ge 1 ] || tries=1
  BEGAN=$(date +%s)
  for _ in $(seq 1 "$tries"); do
    seen=$(console_now)
    # Each new step said once, with the minutes since the wait began; one that
    # still speaks of sudo or ssh is not his owner's road here, and is passed over.
    fresh=$(steps_of "$seen" | tail -n +"$((STEPS_SINCE + 1))")
    if [ -n "$fresh" ]; then
      mins=$(( ($(date +%s) - BEGAN) / 60 ))
      while IFS= read -r step; do
        case "$step" in *sudo*|*ssh*) ;; *) say "  [$mins min] $step" ;; esac
      done <<< "$fresh"
      STEPS_SINCE=$(( STEPS_SINCE + $(printf '%s\n' "$fresh" | wc -l) ))
    fi
    last=$( { printf '%s\n' "$seen" | grep -E "$MARKS" || true; } | tail -n +"$((SINCE + 1))" | tail -n1)
    lapsed=0
    case "$last" in
      *"My owner has joined me"*)
        say ""
        # The owner's own phone asks for another phone's invitation (#1461).
        say "Jeeves is on duty and already has his owner. For another phone of yours, ask from the phone"
        say "already his: on the iPhone, Orders › Phones and devices › Another phone; on Android, Orders › The connection › Invite another phone of mine."
        backups_word
        trial_word
        exit 0
        ;;
      *"jeeves://pair"*)
        link=$(printf '%s' "$last" | grep -o 'jeeves://pair?[^[:space:]]*')
        # The console keeps every invitation he ever printed; one past its
        # hour is dead, and he prints a fresh one within the minute.
        exp=$(printf '%s' "$link" | grep -oE '[?&]exp=[0-9]+' | grep -oE '[0-9]+' || true)
        if [ -n "$exp" ] && [ "$exp" -le "$(date +%s)" ]; then
          lapsed=1
          nap 1
          continue
        fi
        say ""
        say "Jeeves is on duty. On the phone that is to be yours (any of your phones may join), with Tailscale on:"
        invitation_code "$link"
        say ""
        say "  $link"
        say ""
        if [ -n "$exp" ]; then
          left=$(( (exp - $(date +%s) + 59) / 60 ))
          say "It works once and lapses in $left minutes; should it lapse, run this again for the newest."
        else
          say "It works once and keeps half an hour; should it lapse, run this again for the newest."
        fi
        backups_word
        trial_word
        exit 0
        ;;
      *"has not joined your tailnet"*)
        fail "he has not joined your tailnet: the Tailscale key was refused; it most likely expired. Make a fresh one-off key (tagged tag:jeeves, pre-approved). Run this again: $AGAIN. Paste the fresh key at the Tailscale key question; Enter there keeps the spent one."
        ;;
      *"could not be fetched"*)
        if [ "$SOURCE" = licence ]; then
          fail "his image could not be fetched with your licence; the reason is among the steps his machine said above. Once that is seen to, run this again: $AGAIN"
        fi
        fail "his image could not be fetched. Run this again and give a pull token (read:packages) from a GitHub account that can see it: $AGAIN"
        ;;
    esac
    nap 1
  done
  say ""
  if [ "$lapsed" = 1 ]; then
    say "His last invitation has lapsed; he offers a fresh one within the minute. Run this"
    say "again shortly for it; nothing is made twice:  $AGAIN"
    trial_word
    exit 0
  fi
  say "He is still on his way: a first boot takes about ten minutes. Run this again shortly"
  say "for his invitation; nothing is made twice:  $AGAIN"
  trial_word
  exit 0
}

# The name of what leave keeps, and the snapshots it can prove are his.
kept_gcp_begin() {
  NUMBER=$(gc projects describe "$PROJECT" --format='value(projectNumber)') && [ -n "$NUMBER" ] \
    || fail "could not read $PROJECT's number, which his backup bucket is named by; nothing was changed."
  BUCKET="$NAME-backups-${NUMBER: -6}"
  SA="$NAME-host@$PROJECT.iam.gserviceaccount.com"
  SNAP_FILTER="name~^$NAME-leaving-"
}
ready_snapshots() {
  local listed snap status mark pattern="^${NAME}-leaving-[0-9]{8}-[0-9]{4}(-[0-9]+)?$"
  listed=$(gc compute snapshots list --filter="$SNAP_FILTER" --format='value(name,status,labels.jeeves-leaving)') || return 1
  SNAPS=""
  while read -r snap status mark; do
    if [[ "$snap" =~ $pattern ]] && [ "$status" = READY ] && [ "$mark" = "$NAME" ]; then SNAPS+="$snap"$'\n'; fi
  done <<<"$listed"
}
# The usual bucket description and the raw one both may name its project.
# An empty answer proves no ownership.
bucket_project_number() { # usual description, raw description
  python3 -I -c 'import json,sys
def read(path):
 try:
  with open(path) as f: return json.load(f)
 except (OSError,ValueError): return {}
usual,raw=read(sys.argv[1]),read(sys.argv[2])
if not isinstance(usual,dict): usual={}
if not isinstance(raw,dict): raw={}
print(usual.get("project_number") or usual.get("projectNumber") or raw.get("projectNumber") or "")' "$1" "$2"
}

# ---------------------------------------------------------------- Google Cloud, leaving

# Taking him down (H49, #1977): everything the installer made for this household
# goes, except what holds him. His backup bucket stays, with every backup in it, and
# so does a last snapshot of his disk, made first; deleting those is a separate step,
# for when the owner has a copy elsewhere. It looks before it touches anything, says
# what will go and what will stay, and asks for his name typed back. Like the
# install, each step looks first, and after a failed call looks again, so a run cut
# off halfway is finished by the next one.
leave_gcp() {
  gcp_begin
  say "Looking at what Jeeves \"$NAME\" has in $PROJECT. Nothing is changed yet."

  # Where he stands: his machine's zone, else his disk's (a run cut off after his
  # machine went), else, for the regional things, wherever his network stands. A
  # look that fails ends the run, and is never read as an absence.
  ZONE=$(gc compute instances list --filter="name=$NAME" --format='value(name,zone.basename())' | awk -v n="$NAME" '$1 == n { print $2 }') \
    || fail "could not look for his machine in $PROJECT; nothing was changed."
  # Two machines by his name, in two zones, are not told apart by a guess.
  case "$ZONE" in
    *$'\n'*) fail "machines named \"$NAME\" stand in more than one zone (${ZONE//$'\n'/, }), and I cannot tell which of them this installer made, so nothing was changed. If one of them is his, run this again under the name he was made with: JEEVES_NAME=<his name> bash install.sh gcp leave" ;;
  esac
  HAS_INSTANCE=0
  [ -z "$ZONE" ] || HAS_INSTANCE=1
  # A machine is his by what the installer wrote on it and by the network it was made
  # for, never by its name alone: a name is easily given to another machine by hand. A
  # machine that cannot be read is never taken for one that is not his, nor the reverse.
  if [ "$HAS_INSTANCE" = 1 ]; then
    gc compute instances describe "$NAME" --zone "$ZONE" --format=json >"$TMP/machine.json" 2>"$ERR" \
      || { cat "$ERR" >&2; fail "could not read the machine named \"$NAME\" ($ZONE) to tell whether this installer made it; nothing was changed."; }
    MINE=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        box = json.load(f)
    items = (box.get("metadata") or {}).get("items") or []
    marked = any(str(i.get("key", "")).startswith("jeeves-") for i in items)
    nets = [str(i.get("network", "")) for i in box.get("networkInterfaces") or []]
    print("yes" if marked and nets and all(n.endswith("/" + sys.argv[2]) for n in nets) else "no")
except (OSError, ValueError, AttributeError, TypeError):
    print("UNREADABLE")' "$TMP/machine.json" "$NAME-net" 2>/dev/null) || MINE=UNREADABLE
    case "$MINE" in
      yes) ;;
      no) fail "a machine named \"$NAME\" stands in $PROJECT ($ZONE) that this installer did not make, so nothing was changed. If his Jeeves was made under another name, run this again under that name: JEEVES_NAME=<his name> bash install.sh gcp leave" ;;
      *) fail "could not tell whether the machine named \"$NAME\" ($ZONE) is one this installer made; nothing was changed." ;;
    esac
  fi
  HAS_DISK=0
  DISK_ZONE=""
  if [ "$HAS_INSTANCE" = 1 ]; then
    # His machine names the disk it boots from; another disk with the same name is no guide.
    BOOT_DISK=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        box = json.load(f)
    disks = box["disks"]
    if not isinstance(disks, list):
        raise ValueError
    if not all(isinstance(d, dict) and isinstance(d["source"], str) for d in disks):
        raise ValueError
    # The installer gives him one disk, which he boots from; a machine with more, or
    # booting from another, is not as it made him, and its disks are not told apart here.
    only = disks[0] if len(disks) == 1 else None
    print("yes" if only and only.get("boot") is True and only["source"].endswith("/zones/" + sys.argv[2] + "/disks/" + sys.argv[3]) else "no")
except (OSError, ValueError, AttributeError, TypeError, KeyError):
    print("UNREADABLE")' "$TMP/machine.json" "$ZONE" "$NAME" 2>/dev/null) || BOOT_DISK=UNREADABLE
    case "$BOOT_DISK" in
      yes) HAS_DISK=1; DISK_ZONE=$ZONE ;;
      no) fail "I cannot tell which disk is his: the machine named \"$NAME\" does not boot from a disk named \"$NAME\" in $ZONE and nothing else, so nothing was changed." ;;
      *) fail "could not read which disk the machine named \"$NAME\" uses; nothing was changed." ;;
    esac
  else
    DISK_ZONE=$(gc compute disks list --filter="name=$NAME" --format='value(name,zone.basename())' | awk -v n="$NAME" '$1 == n { print $2 }') \
      || fail "could not look for his disk in $PROJECT; nothing was changed."
    case "$DISK_ZONE" in
      *$'\n'*) fail "disks named \"$NAME\" stand in more than one zone (${DISK_ZONE//$'\n'/, }), and I cannot tell which this installer made, so nothing was changed." ;;
    esac
    if [ -n "$DISK_ZONE" ]; then
      gc compute disks describe "$NAME" --zone "$DISK_ZONE" --format=json >"$TMP/disk.json" 2>"$ERR" \
        || { cat "$ERR" >&2; fail "could not read the disk named \"$NAME\" ($DISK_ZONE); nothing was changed."; }
      DISK_MINE=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        disk = json.load(f)
    users = disk.get("users") or []
    policies = disk.get("resourcePolicies") or []
    if not isinstance(users, list) or not isinstance(policies, list) or not all(isinstance(p, str) for p in policies):
        raise ValueError
    if users:
        print("ATTACHED")
    elif any(p.endswith("/resourcePolicies/" + sys.argv[2] + "-daily") for p in policies):
        print("yes")
    else:
        print("UNKNOWN")
except (OSError, ValueError, AttributeError, TypeError):
    print("UNREADABLE")' "$TMP/disk.json" "$NAME" 2>/dev/null) || DISK_MINE=UNREADABLE
      case "$DISK_MINE" in
        yes) HAS_DISK=1 ;;
        ATTACHED) fail "the disk named \"$NAME\" belongs to another machine, so nothing was changed." ;;
        UNKNOWN) fail "I cannot tell this installer made the disk named \"$NAME\", so nothing was changed. You may delete it by hand in the Google Cloud console once you are sure it is his." ;;
        *) fail "could not read whether the disk named \"$NAME\" is his; nothing was changed." ;;
      esac
    fi
  fi
  [ -n "$ZONE" ] || ZONE=$DISK_ZONE
  # Whether his disk carries his daily schedule: one more proof, for a schedule from an install
  # that wrote no mark. His disk is read here whichever way it was found.
  DISK_HAS_SCHEDULE=no
  if [ "$HAS_DISK" = 1 ]; then
    if [ "$HAS_INSTANCE" = 1 ]; then
      gc compute disks describe "$NAME" --zone "$DISK_ZONE" --format=json >"$TMP/disk.json" 2>"$ERR" \
        || { cat "$ERR" >&2; fail "could not read the disk named \"$NAME\" ($DISK_ZONE); nothing was changed."; }
    fi
    DISK_HAS_SCHEDULE=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        disk = json.load(f)
    policies = disk.get("resourcePolicies") or []
    if not isinstance(policies, list) or not all(isinstance(p, str) for p in policies):
        raise ValueError
    print("yes" if any(p.endswith("/resourcePolicies/" + sys.argv[2]) for p in policies) else "no")
except (OSError, ValueError, AttributeError, TypeError):
    sys.exit(1)' "$TMP/disk.json" "$NAME-daily" 2>/dev/null) \
      || fail "could not read which schedules the disk named \"$NAME\" carries; nothing was changed."
  fi
  REGION=""
  [ -z "$ZONE" ] || REGION=${ZONE%-*}
  if [ -z "$REGION" ]; then
    for placed in "networks subnets $NAME-subnet" "routers $NAME-router" "resource-policies $NAME-daily"; do
      # shellcheck disable=SC2086  # the words of a gcloud group, split on purpose
      REGION=$(gc compute ${placed% *} list --filter="name=${placed##* }" --format='value(name,region.basename())' | awk -v n="${placed##* }" '$1 == n { print $2 }') \
        || fail "could not look for ${placed##* } in $PROJECT; nothing was changed."
      REGION=${REGION%%$'\n'*}
      [ -z "$REGION" ] || break
    done
  fi
  [ -n "$REGION" ] || REGION=${JEEVES_GCP_REGION:-us-central1}
  [ -n "$ZONE" ] || ZONE=${JEEVES_GCP_ZONE:-$REGION-a}

  kept_gcp_begin
  TS_SECRET="$NAME-tailscale-key"
  GH_SECRET="$NAME-ghcr-token"
  LIC_SECRET="$NAME-licence"
  SNAP="$NAME-leaving-$(date -u +%Y%m%d-%H%M)"
  # A snapshot already standing under that name was made by an earlier run, of his disk as
  # it was then; it is never taken for this run's own, so this one is given a name of its own.
  snap_base=$SNAP
  n=1
  while present compute snapshots describe "$SNAP"; do
    n=$(( n + 1 ))
    SNAP="$snap_base-$n"
  done

  # Whether a grant stands on a resource: HELD is yes or no. A policy that cannot be
  # read ends the run: "could not tell" is never read as "no".
  HELD=""
  holds() { # role, member, then the words that read the policy (projects get-iam-policy NAME, …)
    local role=$1 member=$2
    shift 2
    gc "$@" --format=json >"$TMP/policy.json" 2>"$ERR" || { cat "$ERR" >&2; fail "could not read who holds access ($*); nothing more was done."; }
    HELD=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        bindings = json.load(f).get("bindings", [])
    print("yes" if any(b.get("role") == sys.argv[2] and sys.argv[3] in b.get("members", []) for b in bindings) else "no")
except (OSError, ValueError, AttributeError, TypeError):
    print("UNREADABLE")' "$TMP/policy.json" "$role" "$member" 2>/dev/null) || HELD=UNREADABLE
    [ "$HELD" != UNREADABLE ] || fail "could not read who holds access ($*); nothing more was done."
  }

  # What stands is looked at once and said; only what was seen is touched.
  GOING=()
  LEFT_ALONE=()
  stands() { # variable, what to call it, then the look's arguments
    local var=$1 label=$2
    shift 2
    if present "$@"; then printf -v "$var" 1; GOING+=("$label"); else printf -v "$var" 0; fi
  }
  # What a thing says of itself, for the marks the installer wrote on it: the field wanted (a
  # dotted path into its json), then the words that describe it. SEEN is its value, empty where
  # it says none; a thing that is not there returns 1. One that cannot be read ends the run:
  # "could not tell" is never "no".
  SEEN=""
  unread() { fail "could not read how ($*) was made, to tell whether this installer made it; nothing was changed."; }
  mark_of() {
    local field=$1
    shift
    present "$@" || return 1
    gc "$@" --format=json >"$TMP/seen.json" 2>"$ERR" || { cat "$ERR" >&2; unread "$@"; }
    SEEN=$(json_field "$TMP/seen.json" "$field") || unread "$@"
  }
  # What bears his name and is not proven his is never deleted: it is named, and left to be
  # judged by hand.
  left() { LEFT_ALONE+=("$1"); }

  # What an earlier leave of his proved before it took his machine and disk, written on its last
  # snapshot: a run cut off after they went could not prove his network and schedule again. Only
  # a ready snapshot by the leaving name that carries his own label speaks; one made by hand does not.
  ready_snapshots || fail "could not look for his snapshots in $PROJECT; nothing was changed."
  SNAP_NET=0
  SNAP_DAILY=0
  for snap in $SNAPS; do
    if mark_of labels.jeeves-leaving compute snapshots describe "$snap" && [ "$SEEN" = "$NAME" ]; then
      SEEN=$(json_field "$TMP/seen.json" labels.jeeves-net) || unread compute snapshots describe "$snap"
      [ "$SEEN" != his ] || SNAP_NET=1
      SEEN=$(json_field "$TMP/seen.json" labels.jeeves-daily) || unread compute snapshots describe "$snap"
      [ "$SEEN" != his ] || SNAP_DAILY=1
    fi
  done

  # His service account is his by the name the installer gives it, never by its address alone;
  # not his, it is not touched, nor is any grant it holds, and its word is no proof of a secret.
  HAS_SA=0
  if mark_of displayName iam service-accounts describe "$SA"; then
    if [ "$SEEN" = "Jeeves's host" ]; then HAS_SA=1; else left "the service account $SA, and every grant it holds"; fi
  fi
  [ "$HAS_INSTANCE" = 0 ] || GOING+=("his machine ($NAME, $ZONE)")
  [ "$HAS_DISK" = 0 ] || GOING+=("his disk ($NAME), once a last snapshot of it is made")

  # His network is his by the mark the installer wrote on it, or because his own proven machine
  # stands on it. What stands on it goes only if it is his, and it is his only if it is on it.
  NET_HIS=0
  HAS_NET=0
  NET_THERE=0
  NET_WITH=()
  if mark_of description compute networks describe "$NAME-net"; then
    NET_THERE=1
    if [ "$SEEN" = "$MADE_BY" ] || [ "$HAS_INSTANCE" = 1 ] || [ "$SNAP_NET" = 1 ]; then NET_HIS=1; HAS_NET=1; fi
  fi
  HAS_DOOR=0
  # Google keeps a network while any rule stands on it, however it was made (egress, deny,
  # disabled, aimed at tags), so every rule on his network goes with it. Those on other
  # networks are not his. The old ssh door is named only if it is on his network.
  gc compute firewall-rules list --format=json >"$TMP/firewall-rules.json" 2>"$ERR" \
    || { cat "$ERR" >&2; fail "could not look at the firewall rules of $PROJECT; nothing was changed."; }
  ON_HIS_NET=$(python3 -I -c '
import json, sys
try:
    with open(sys.argv[1]) as f:
        rules = json.load(f)
    if not isinstance(rules, list):
        raise ValueError
    names = [str(r["name"]) for r in rules if str(r.get("network", "")).endswith("/" + sys.argv[2])]
except (OSError, ValueError, AttributeError, TypeError, KeyError):
    sys.exit(1)
print("\n".join(names))' "$TMP/firewall-rules.json" "$NAME-net" 2>/dev/null) \
    || fail "could not read the firewall rules of $PROJECT; nothing was changed."
  HAS_RULES=()
  NET_RULES=""
  if [ "$NET_HIS" = 0 ]; then
    # A network not proven his takes what stands on it into its one entry, said below.
    while IFS= read -r rule; do [ -z "$rule" ] || NET_RULES="${NET_RULES:+$NET_RULES, }$rule"; done <<<"$ON_HIS_NET"
    ON_HIS_NET=""
  fi
  while IFS= read -r rule; do
    if [ "$rule" = "$NAME-iap-ssh" ]; then
      HAS_DOOR=1
      GOING+=("an ingress rule an earlier installer left ($NAME-iap-ssh)")
    elif [ -n "$rule" ]; then
      HAS_RULES+=("$rule")
      GOING+=("a firewall rule on his network ($rule)")
    fi
  done <<<"$ON_HIS_NET"
  # His router and subnet are his if his network is, and they stand on it.
  HAS_ROUTER=0
  HAS_NAT=0
  if mark_of network compute routers describe "$NAME-router" --region "$REGION"; then
    if [ "$NET_HIS" = 1 ] && [[ "$SEEN" == */"$NAME-net" ]]; then
      HAS_ROUTER=1
      stands HAS_NAT "his way out to the internet (Cloud NAT, $NAME-nat)" compute routers nats describe "$NAME-nat" --router "$NAME-router" --region "$REGION"
      GOING+=("his router ($NAME-router)")
    elif [ "$NET_THERE" = 1 ] && [[ "$SEEN" == */"$NAME-net" ]]; then
      NET_WITH+=("router $NAME-router, with any way out on it")
    else
      left "the router ($NAME-router), with its way out ($NAME-nat) if it has one, which does not stand on $NAME-net"
    fi
  fi
  HAS_SUBNET=0
  if mark_of network compute networks subnets describe "$NAME-subnet" --region "$REGION"; then
    if [ "$NET_HIS" = 1 ] && [[ "$SEEN" == */"$NAME-net" ]]; then HAS_SUBNET=1; GOING+=("his subnet ($NAME-subnet)")
    elif [ "$NET_THERE" = 1 ] && [[ "$SEEN" == */"$NAME-net" ]]; then NET_WITH+=("subnet $NAME-subnet")
    else left "the subnet ($NAME-subnet), which does not stand on $NAME-net"; fi
  fi
  [ "$HAS_NET" = 0 ] || GOING+=("his private network ($NAME-net)")
  # A network not proven his is one entry, with what stands on it named: its subnet, router and rules.
  if [ "$NET_THERE" = 1 ] && [ "$NET_HIS" = 0 ]; then
    [ -z "$NET_RULES" ] || NET_WITH+=("firewall rules $NET_RULES")
    words="the private network ($NAME-net)"
    for ((i = 0; i < ${#NET_WITH[@]}; i++)); do
      if [ "$i" = 0 ]; then words="$words, with its "; elif [ "$i" = $((${#NET_WITH[@]} - 1)) ]; then words="$words and "; else words="$words, "; fi
      words="$words${NET_WITH[$i]}"
    done
    left "$words"
  fi
  # His schedule is his by the mark on it, or because his own disk carries it.
  HAS_POLICY=0
  if mark_of description compute resource-policies describe "$NAME-daily" --region "$REGION"; then
    if [ "$SEEN" = "$MADE_BY" ] || [ "$DISK_HAS_SCHEDULE" = yes ] || [ "$SNAP_DAILY" = 1 ]; then
      HAS_POLICY=1
      GOING+=("his daily snapshots schedule ($NAME-daily; the snapshots it made stay)")
    else
      left "the daily snapshots schedule ($NAME-daily)"
    fi
  fi
  # A secret is his by the label the installer put on it; or, in an install made before the label,
  # because his own service account is allowed to read it. A label that names another household's
  # is never overruled by a grant.
  HAS_SECRETS=()
  for secret in "$TS_SECRET" "$GH_SECRET" "$LIC_SECRET"; do
    if mark_of labels.jeeves-installer secrets describe "$secret"; then
      mine=0
      if [ "$SEEN" = "$NAME" ]; then
        mine=1
      elif [ -z "$SEEN" ] && [ "$HAS_SA" = 1 ]; then
        holds roles/secretmanager.secretAccessor "serviceAccount:$SA" secrets get-iam-policy "$secret"
        [ "$HELD" != yes ] || mine=1
      fi
      if [ "$mine" = 1 ]; then HAS_SECRETS+=("$secret"); GOING+=("his secret $secret"); else left "the secret $secret"; fi
    fi
  done
  HAS_PROJECT_GRANT=0
  if [ "$HAS_SA" = 1 ]; then
    holds roles/compute.viewer "serviceAccount:$SA" projects get-iam-policy "$PROJECT"
    if [ "$HELD" = yes ]; then HAS_PROJECT_GRANT=1; GOING+=("his service account's right to look at the machines of $PROJECT"); fi
  fi
  HAS_BUCKET=0
  HAS_BUCKET_GRANT=0
  if present storage buckets describe "gs://$BUCKET"; then
    HAS_BUCKET=1
    if [ "$HAS_SA" = 1 ]; then
      holds roles/storage.objectCreator "serviceAccount:$SA" storage buckets get-iam-policy "gs://$BUCKET"
      if [ "$HELD" = yes ]; then HAS_BUCKET_GRANT=1; GOING+=("his service account's right to add to gs://$BUCKET"); fi
    fi
  fi
  [ "$HAS_SA" = 0 ] || GOING+=("his service account ($SA)")

  # What is left of him, said at the end of every run that ends well.
  kept_words() {
    say ""
    say "Kept, for you to delete yourself when you are sure he need not come back:"
    [ "$HAS_BUCKET" = 0 ] || say "  - his backup bucket, gs://$BUCKET, and every backup in it"
    for snap in $SNAPS; do say "  - a snapshot of his disk, $snap"; done
    [ "${SNAP_LIST_FAILED:-0}" = 0 ] || say "  - his snapshots could not be listed just now; they are under Compute Engine › Snapshots"
    say "  - the daily snapshots his schedule made, if any stand (Compute Engine › Snapshots)"
    say "A small storage bill goes on for these until you delete them."
    say ""
    say "One thing of his lives outside your Google Cloud, and is yours to take away: in the Tailscale admin console"
    say "(https://login.tailscale.com/admin/machines) remove his machine, and under Settings › Keys revoke the auth key you gave him."
    # His household comes back from his backups where they stand, else from his disk's last snapshot.
    if [ "$HAS_BUCKET" = 1 ]; then
      say ""
      say "To bring his household back, download his newest backup from gs://$BUCKET (Cloud Storage in the console):"
      say "a Mac's Jeeves restores from it at its welcome (Restore from a backup) with his twelve words. Running this"
      say "installer again under the same name ($AGAIN) makes him a new machine, starting afresh; it does not restore him."
    elif [ -n "$SNAPS" ]; then
      say ""
      say "To bring his household back, make his disk again from a kept snapshot (Compute Engine › Snapshots › Create disk)."
      say "Running this installer again under the same name ($AGAIN) makes him a new machine, starting afresh;"
      say "it does not restore him."
    elif [ "${SNAP_LIST_FAILED:-0}" = 1 ]; then
      say ""
      say "To bring his household back, look under Compute Engine › Snapshots: if a snapshot of his disk stands there,"
      say "his disk can be made again from it (Create disk). Running this installer again under the same name ($AGAIN)"
      say "makes him a new machine, starting afresh; it does not restore him."
    fi
  }
  # What bears his name and was not proven his, said before he is asked and again at the end.
  left_words() {
    [ "${#LEFT_ALONE[@]}" != 0 ] || return 0
    say ""
    say "Left alone, because I cannot tell this installer made it:"
    for thing in "${LEFT_ALONE[@]}"; do say "  - $thing"; done
    say "If you are sure one of them is his, you may delete it by hand in the Google Cloud console."
  }

  if [ "${#GOING[@]}" = 0 ]; then
    say ""
    if [ "${#LEFT_ALONE[@]}" = 0 ]; then
      say "Nothing the installer made for \"$NAME\" stands in $PROJECT, so there is nothing to take down."
    else
      say "Nothing that I can tell the installer made for \"$NAME\" stands in $PROJECT, so there is nothing to take down."
    fi
    left_words
    if [ "$HAS_BUCKET" = 1 ] || [ -n "$SNAPS" ]; then kept_words; fi
    exit 0
  fi

  say ""
  say "What will go:"
  for thing in "${GOING[@]}"; do say "  - $thing"; done
  left_words
  say ""
  say "What will stay, for you to delete yourself when you are sure he need not come back:"
  [ "$HAS_BUCKET" = 0 ] || say "  - his backup bucket, gs://$BUCKET, and every backup in it"
  [ "$HAS_DISK" = 0 ] || say "  - a last snapshot of his disk, $SNAP, made now, before his disk goes"
  for snap in $SNAPS; do say "  - the snapshot of his disk an earlier leave made, $snap"; done
  say "  - the daily snapshots his schedule made, if any stand"
  say "A small storage bill goes on for what stays, until you delete it."
  say ""
  # Without a terminal the answer is given outright, and only his name is the answer.
  ANSWER=${JEEVES_LEAVE_CONFIRM:-$(ask "Type his name ($NAME) to take him down: " "")}
  [ "$ANSWER" = "$NAME" ] \
    || fail "I take him down only when you give me his name ($NAME), and nothing was changed. To confirm without a terminal: JEEVES_LEAVE_CONFIRM=$NAME $LEAVE_AGAIN"

  # Each thing is taken down if it stands; after a failed call it is looked at again.
  take_down() { # label, then the look's arguments, --, the deleting's arguments
    local label=$1 look=()
    shift
    while [ "$1" != -- ]; do look+=("$1"); shift; done
    shift
    present "${look[@]}" || return 0
    say "  taking down his $label"
    gc "$@" >/dev/null 2>"$ERR" && return 0
    cp "$ERR" "$ERR.made"
    present "${look[@]}" || return 0
    cat "$ERR.made" >&2
    fail "his $label could not be taken down. Once the error above is seen to, run this again: $LEAVE_AGAIN"
  }
  unbind() { # label, role, member, the resource's group (projects | storage buckets), the resource, then any flag
    local label=$1 role=$2 member=$3 group=() resource=$5
    read -ra group <<<"$4"
    shift 5
    holds "$role" "$member" "${group[@]}" get-iam-policy "$resource"
    [ "$HELD" = yes ] || return 0
    say "  taking back $label"
    gc "${group[@]}" remove-iam-policy-binding "$resource" --member "$member" --role "$role" "$@" >/dev/null 2>"$ERR" && return 0
    cp "$ERR" "$ERR.made"
    holds "$role" "$member" "${group[@]}" get-iam-policy "$resource"
    [ "$HELD" = yes ] || return 0
    cat "$ERR.made" >&2
    fail "$label could not be taken back. Once the error above is seen to, run this again: $LEAVE_AGAIN"
  }

  # The last snapshot of his disk comes first, with him stopped so that it holds still,
  # and nothing is deleted until it is seen ready. If it cannot be had, he is left as he
  # is (stopped), and the plain installer starts him again.
  snapshot_words() { # why it could not be had
    local left=""
    [ "$HAS_INSTANCE" = 0 ] || left=" His machine is left stopped; running the installer again starts him: $AGAIN"
    fail "a last snapshot of his disk $1, so nothing was taken down: his disk, and the household on it, are as they were.$left"
  }
  if [ "$HAS_DISK" = 1 ]; then
    if [ "$HAS_INSTANCE" = 1 ]; then
      status=$(gc compute instances describe "$NAME" --zone "$ZONE" --format='value(status)') \
        || fail "could not tell how his machine is; nothing was taken down."
      case "$status" in
        TERMINATED|STOPPED) ;;
        *)
          # A suspended machine holds what it was doing in memory, some of it not yet on its
          # disk: it is woken first, and stopped like any other, so that the disk is whole.
          if [ "$status" = SUSPENDED ]; then
            say "  his machine is suspended, and what it holds in memory is not all on its disk; waking him first, then stopping him"
            if ! gc compute instances resume "$NAME" --zone "$ZONE" >/dev/null 2>"$ERR"; then
              cp "$ERR" "$ERR.made"
              status=$(gc compute instances describe "$NAME" --zone "$ZONE" --format='value(status)' 2>/dev/null || true)
              case "$status" in
                RUNNING|TERMINATED|STOPPED) ;;
                *) cat "$ERR.made" >&2; fail "his machine could not be woken from its suspension, so nothing was taken down. Once the error above is seen to, run this again: $LEAVE_AGAIN" ;;
              esac
            fi
          fi
          say "  stopping his machine, so that his disk holds still while it is copied"
          if ! gc compute instances stop "$NAME" --zone "$ZONE" >/dev/null 2>"$ERR"; then
            cp "$ERR" "$ERR.made"
            status=$(gc compute instances describe "$NAME" --zone "$ZONE" --format='value(status)' 2>/dev/null || true)
            case "$status" in
              TERMINATED|STOPPED) ;;
              *) cat "$ERR.made" >&2; fail "his machine could not be stopped, so nothing was taken down. Once the error above is seen to, run this again: $LEAVE_AGAIN" ;;
            esac
          fi
          ;;
      esac
    fi
    # Its name was found free when he was looked at, but another leave may take it while this one
    # waits to be confirmed: so the snapshot carries this run's own mark, and one found by its name
    # after a failed making is taken for this run's only if it bears that mark.
    # What this run proved of his network and schedule is written on the snapshot too: once his
    # machine and disk are gone, a run cut off here could not prove them again, and they would stand for good.
    SNAP_LABELS="jeeves-leaving=$NAME"
    [ "$NET_HIS" = 0 ] || SNAP_LABELS="$SNAP_LABELS,jeeves-net=his"
    [ "$HAS_POLICY" = 0 ] || SNAP_LABELS="$SNAP_LABELS,jeeves-daily=his"
    SNAP_MARK="jeeves leave of $NAME, run $(date -u +%Y%m%dT%H%M%S)-$$-$RANDOM"
    say "  making a last snapshot of his disk ($SNAP)"
    for attempt in $(seq 1 15); do
      if gc compute snapshots create "$SNAP" --source-disk "$NAME" --source-disk-zone "$DISK_ZONE" --description "$SNAP_MARK" --labels="$SNAP_LABELS" >/dev/null 2>"$ERR"; then break; fi
      if grep -Eiq 'rate exceeded|RATE_LIMIT' "$ERR" && [ "$attempt" -lt 15 ]; then
        say "  Google lets a disk be copied only once in ten minutes; waiting, then trying again"
        nap 10
        continue
      fi
      cp "$ERR" "$ERR.made"
      present compute snapshots describe "$SNAP" || { cat "$ERR.made" >&2; snapshot_words "could not be made"; }
      mark=$(gc compute snapshots describe "$SNAP" --format='value(description)' 2>/dev/null) || mark=""
      [ "$mark" = "$SNAP_MARK" ] \
        || snapshot_words "could not be made: another run made one by its name ($SNAP) while this one waited, of his disk as it was then, and it is never taken for this one's"
      break
    done
    status=""
    # A first snapshot of a whole disk can take some minutes: up to about a quarter of an hour.
    for n in $(seq 1 34); do
      status=$(gc compute snapshots describe "$SNAP" --format='value(status)' 2>/dev/null) || status=""
      [ "$status" != READY ] || break
      [ "$status" != FAILED ] || break
      nap "$(( n < 6 ? n : 6 ))"
    done
    [ "$status" = READY ] || snapshot_words "is not ready (Google says: ${status:-nothing})"
    say "  the snapshot is ready"
  fi

  [ "$HAS_INSTANCE" = 0 ] || take_down "machine" compute instances describe "$NAME" --zone "$ZONE" -- compute instances delete "$NAME" --zone "$ZONE"
  [ "$HAS_DISK" = 0 ] || take_down "disk" compute disks describe "$NAME" --zone "$DISK_ZONE" -- compute disks delete "$NAME" --zone "$DISK_ZONE"
  [ "$HAS_DOOR" = 0 ] || take_down "ingress rule $NAME-iap-ssh" compute firewall-rules describe "$NAME-iap-ssh" -- compute firewall-rules delete "$NAME-iap-ssh"
  for rule in ${HAS_RULES[@]+"${HAS_RULES[@]}"}; do
    take_down "firewall rule $rule" compute firewall-rules describe "$rule" -- compute firewall-rules delete "$rule"
  done
  [ "$HAS_NAT" = 0 ] || take_down "way out (Cloud NAT)" compute routers nats describe "$NAME-nat" --router "$NAME-router" --region "$REGION" -- \
    compute routers nats delete "$NAME-nat" --router "$NAME-router" --region "$REGION"
  [ "$HAS_ROUTER" = 0 ] || take_down "router" compute routers describe "$NAME-router" --region "$REGION" -- compute routers delete "$NAME-router" --region "$REGION"
  [ "$HAS_SUBNET" = 0 ] || take_down "subnet" compute networks subnets describe "$NAME-subnet" --region "$REGION" -- \
    compute networks subnets delete "$NAME-subnet" --region "$REGION"
  [ "$HAS_NET" = 0 ] || take_down "network" compute networks describe "$NAME-net" -- compute networks delete "$NAME-net"
  [ "$HAS_POLICY" = 0 ] || take_down "daily snapshots schedule" compute resource-policies describe "$NAME-daily" --region "$REGION" -- \
    compute resource-policies delete "$NAME-daily" --region "$REGION"
  for secret in ${HAS_SECRETS[@]+"${HAS_SECRETS[@]}"}; do
    take_down "secret $secret" secrets describe "$secret" -- secrets delete "$secret"
  done
  # His account's grants come off while it still stands: once it is gone they are
  # named only by a number, and no longer by it. The bucket and its other grants stay.
  [ "$HAS_PROJECT_GRANT" = 0 ] || unbind "his service account's right to look at the machines of $PROJECT" roles/compute.viewer "serviceAccount:$SA" projects "$PROJECT" --condition=None
  [ "$HAS_BUCKET_GRANT" = 0 ] || unbind "his service account's right to add to gs://$BUCKET" roles/storage.objectCreator "serviceAccount:$SA" "storage buckets" "gs://$BUCKET"
  [ "$HAS_SA" = 0 ] || take_down "service account" iam service-accounts describe "$SA" -- iam service-accounts delete "$SA"
  # The kept mark goes only on a bucket this installer made for him (marked
  # jeeves-made at its making). One taken up as it stood may hold another's
  # things, so it is never marked, and forget never deletes it.
  if [ "$HAS_BUCKET" = 1 ]; then
    local made_mark=""
    if gc storage buckets describe "gs://$BUCKET" --format=json >"$TMP/leave-bucket.json" 2>/dev/null; then
      made_mark=$(json_field "$TMP/leave-bucket.json" labels.jeeves-made) || made_mark=""
    fi
    if [ "$made_mark" != "$NAME" ]; then
      say "His backup bucket is kept but unmarked, as I cannot show I made it: forget will leave it alone. Delete it by hand once you are sure."
    else
      gc storage buckets update "gs://$BUCKET" --update-labels="jeeves-kept=$NAME" >/dev/null 2>"$ERR" \
        || say "His backup bucket is kept but unmarked: forget will leave it alone. Delete it by hand once you are sure."
    fi
  fi

  say ""
  say "Jeeves \"$NAME\" is taken down."
  if ! ready_snapshots; then SNAP_LIST_FAILED=1; SNAPS=""; fi
  kept_words
  left_words
  exit 0
}

# What leave kept is taken only after he has gone. A name by itself proves no
# bucket or snapshot is his; the project number and his leaving mark must answer.
forget_gcp() {
  gcp_begin
  kept_gcp_begin
  FORGET_AGAIN="bash install.sh gcp forget"
  [ "$NAME" = jeeves ] || FORGET_AGAIN="JEEVES_NAME=$(said "$NAME") $FORGET_AGAIN"
  say "Looking at what Jeeves \"$NAME\" left in $PROJECT. Nothing is changed yet."

  local machines disks bucket_number bucket_mark bucket_made entries newest count snap other
  nothing_stands() {
    machines=$(gc compute instances list --filter="name=$NAME" --format='value(name,zone.basename())') \
      || fail "could not look for his machine; nothing was changed."
    disks=$(gc compute disks list --filter="name=$NAME" --format='value(name,zone.basename())') \
      || fail "could not look for his disk; nothing was changed."
    if [ -n "$(printf '%s\n' "$machines" | awk -v n="$NAME" '$1 == n { print }')" ] \
      || [ -n "$(printf '%s\n' "$disks" | awk -v n="$NAME" '$1 == n { print }')" ] \
      || present iam service-accounts describe "$SA" \
      || present compute networks describe "$NAME-net"; then
      fail "his machine, disk, service account or network still stands under this name. Run leave first: $LEAVE_AGAIN. Nothing was changed."
    fi
  }
  nothing_stands

  ready_snapshots || fail "could not look for his last snapshots; nothing was changed."
  local all_snaps
  all_snaps=$(gc compute snapshots list --filter="$SNAP_FILTER" --format='value(name,status,labels.jeeves-leaving)') \
    || fail "could not look for namesake snapshots; nothing was changed."
  local left=()
  while read -r snap other; do
    [ -n "$snap" ] || continue
    if ! grep -Fxq "$snap" <<<"$SNAPS"; then
      left+=("snapshot $snap (not a ready snapshot marked jeeves-leaving=$NAME)")
    fi
  done <<<"$all_snaps"

  local has_bucket=0
  if present storage buckets describe "gs://$BUCKET"; then
    gc storage buckets describe "gs://$BUCKET" --format=json >"$TMP/forget-bucket.json" 2>"$ERR" \
      || { cat "$ERR" >&2; fail "could not read gs://$BUCKET; nothing was changed."; }
    printf '{}' >"$TMP/forget-raw.json"
    if ! grep -Eq '"(project_number|projectNumber)"' "$TMP/forget-bucket.json"; then
      gc storage buckets describe "gs://$BUCKET" --raw --format=json >"$TMP/forget-raw.json" 2>/dev/null \
        || printf '{}' >"$TMP/forget-raw.json"
    fi
    bucket_number=$(bucket_project_number "$TMP/forget-bucket.json" "$TMP/forget-raw.json")
    bucket_mark=$(json_field "$TMP/forget-bucket.json" labels.jeeves-kept) || bucket_mark=""
    bucket_made=$(json_field "$TMP/forget-bucket.json" labels.jeeves-made) || bucket_made=""
    [ "$bucket_made" = "$NAME" ] || bucket_mark=""
    if [ "$bucket_number" = "$NUMBER" ] && [ "$bucket_mark" = "$NAME" ]; then
      has_bucket=1
      # An empty bucket answers "matched no objects": that is none, not a failure.
      if ! entries=$(gc storage ls "gs://$BUCKET/**" 2>"$ERR"); then
        grep -q "matched no objects" "$ERR" \
          || { cat "$ERR" >&2; fail "could not list the backups in gs://$BUCKET; nothing was changed."; }
        entries=""
      fi
      count=0
      newest=""
      while IFS= read -r entry; do
        if [[ "$entry" =~ /jeeves-household-[0-9]{8}-[0-9]{6}\.tar\.gz\.enc$ ]]; then
          count=$(( count + 1 ))
          if [[ "$entry" > "$newest" ]]; then newest=$entry; fi
        fi
      done <<<"$entries"
    elif [ "$bucket_number" != "$NUMBER" ]; then
      left+=("bucket gs://$BUCKET (it is in another project, or its project cannot be read)")
    else
      left+=("bucket gs://$BUCKET (it carries no mark from his leave; delete it by hand once you are sure)")
    fi
  fi

  if [ "$has_bucket" = 0 ] && [ -z "$SNAPS" ]; then
    say "There is nothing to forget for Jeeves \"$NAME\"."
    for other in ${left[@]+"${left[@]}"}; do say "Left alone: $other"; done
    say "Daily snapshots are left alone; find them at Compute Engine › Snapshots."
    exit 0
  fi
  say "This will delete exactly these things, and they cannot be brought back:"
  for snap in $SNAPS; do say "  - his last snapshot $snap"; done
  if [ "$has_bucket" = 1 ]; then
    say "  - gs://$BUCKET, with $count backup(s), every earlier version and any other objects in it, and the bucket itself"
    if [ -n "$newest" ]; then
      if [[ "$newest" =~ jeeves-household-([0-9]{4})([0-9]{2})([0-9]{2})-([0-9]{2})([0-9]{2})([0-9]{2})\.tar\.gz\.enc$ ]]; then
        say "    Newest backup: $newest (${BASH_REMATCH[1]}-${BASH_REMATCH[2]}-${BASH_REMATCH[3]} ${BASH_REMATCH[4]}:${BASH_REMATCH[5]}:${BASH_REMATCH[6]} UTC)"
      else
        say "    Newest backup: $newest"
      fi
    fi
    say "Download the newest backup first if you may want him back; a Mac's Jeeves restores from it."
  fi
  for other in ${left[@]+"${left[@]}"}; do say "Left alone: $other"; done
  local answer=${JEEVES_FORGET_CONFIRM:-}
  if { : < /dev/tty; } 2>/dev/null; then
    read -rp "Type 'forget $NAME' to forget him: " answer < /dev/tty || true
  fi
  [ "$answer" = "forget $NAME" ] \
    || fail "type 'forget $NAME' exactly. Without a terminal: JEEVES_FORGET_CONFIRM=$(said "forget $NAME") $FORGET_AGAIN. Nothing was changed."
  nothing_stands

  local planned_snaps=$SNAPS
  for snap in $planned_snaps; do
    ready_snapshots || fail "could not look again for his last snapshots. Run this again: $FORGET_AGAIN"
    if ! grep -Fxq "$snap" <<<"$SNAPS"; then
      left+=("snapshot $snap (no longer ready and marked as his)")
      continue
    fi
    present compute snapshots describe "$snap" || continue
    if ! gc compute snapshots delete "$snap" --quiet >"$TMP/forget-delete.out" 2>"$ERR"; then
      present compute snapshots describe "$snap" \
        || continue
      cat "$ERR" >&2
      fail "his snapshot $snap could not be deleted. Run this again: $FORGET_AGAIN"
    fi
  done
  if [ "$has_bucket" = 1 ] && present storage buckets describe "gs://$BUCKET"; then
    gc storage buckets describe "gs://$BUCKET" --format=json >"$TMP/forget-bucket.json" 2>"$ERR" \
      || fail "could not read gs://$BUCKET again. Run this again: $FORGET_AGAIN"
    printf '{}' >"$TMP/forget-raw.json"
    if ! grep -Eq '"(project_number|projectNumber)"' "$TMP/forget-bucket.json"; then
      gc storage buckets describe "gs://$BUCKET" --raw --format=json >"$TMP/forget-raw.json" 2>/dev/null \
        || printf '{}' >"$TMP/forget-raw.json"
    fi
    bucket_number=$(bucket_project_number "$TMP/forget-bucket.json" "$TMP/forget-raw.json")
    bucket_mark=$(json_field "$TMP/forget-bucket.json" labels.jeeves-kept) || bucket_mark=""
    bucket_made=$(json_field "$TMP/forget-bucket.json" labels.jeeves-made) || bucket_made=""
    [ "$bucket_made" = "$NAME" ] || bucket_mark=""
    [ "$bucket_number" = "$NUMBER" ] && [ "$bucket_mark" = "$NAME" ] \
      || fail "gs://$BUCKET no longer proves it is his in this project. It was left alone. Run this again: $FORGET_AGAIN"
    if ! gc storage rm --recursive "gs://$BUCKET" >"$TMP/forget-delete.out" 2>"$ERR"; then
      if present storage buckets describe "gs://$BUCKET"; then
        cat "$ERR" >&2
        fail "his backup bucket could not be deleted. Run this again: $FORGET_AGAIN"
      fi
    fi
  fi
  say "Jeeves \"$NAME\" is forgotten."
  for snap in $planned_snaps; do
    if ! present compute snapshots describe "$snap"; then say "Deleted: last snapshot $snap"; fi
  done
  [ "$has_bucket" = 0 ] || say "Deleted: backup bucket gs://$BUCKET and its $count backup(s)."
  for other in ${left[@]+"${left[@]}"}; do say "Left alone: $other"; done
  say "Daily snapshots were left alone because they carry no mark proving they are his; find them at Compute Engine › Snapshots."
  say "In the Tailscale admin console, remove his machine and revoke his key if they still stand."
}

# ---------------------------------------------------------------- AWS Lightsail

aws_stem() {
  local stem
  stem=$(printf '%s' "$NAME" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9' '-' | tr -s '-' \
    | sed 's/^-*//' | cut -c1-37 | sed 's/-*$//')
  printf '%s' "${stem:-jeeves}"
}

aws_begin() {
  REGION=${AWS_REGION:-$(aws configure get region 2>/dev/null || true)}
  [ -n "$REGION" ] || fail "no AWS region is chosen: set AWS_REGION, then run this again."
  # CloudFormation takes letters, digits and dashes, beginning with a letter:
  # only what it would refuse is changed, so a stack made before is still found.
  # A name that does not begin with a letter is given one in front, never cut
  # down to nothing: a household called 123 must not be taken for 'jeeves'.
  stack_default=$(printf '%s' "$NAME" | tr -c 'A-Za-z0-9-' '-')
  [[ "$stack_default" =~ ^[A-Za-z] ]] || stack_default="jeeves-$stack_default"
  stack_default=$(printf '%s' "$stack_default" | cut -c1-128)
  STACK=${JEEVES_STACK:-$stack_default}
  cf() { aws cloudformation "$@" --region "$REGION"; }

  # The stack's state: its status, NONE when there is none, or a refusal to guess.
  stack_status() {
    local out
    if out=$(cf describe-stacks --stack-name "$STACK" --query 'Stacks[0].StackStatus' --output text 2>&1); then
      printf '%s' "$out"
    elif grep -q 'does not exist' <<<"$out"; then
      printf 'NONE'
    else
      printf '%s\n' "$out" >&2
      return 1
    fi
  }
}

install_aws() {
  aws_begin

  # Bring the stack to rest: wait out what is in hand, clear away what failed.
  status=$(stack_status) || fail "could not look at his stack; nothing was made."
  for _ in 1 2 3 4 5; do
    case "$status" in
      CREATE_IN_PROGRESS) say "His stack is still being made; waiting for it."; cf wait stack-create-complete --stack-name "$STACK" || true ;;
      ROLLBACK_IN_PROGRESS) cf wait stack-rollback-complete --stack-name "$STACK" || true ;;
      DELETE_IN_PROGRESS) cf wait stack-delete-complete --stack-name "$STACK" || true ;;
      UPDATE_*IN_PROGRESS) cf wait stack-update-complete --stack-name "$STACK" || true ;;
      ROLLBACK_COMPLETE|ROLLBACK_FAILED|CREATE_FAILED|DELETE_FAILED)
        say "An earlier attempt failed ($status); clearing it away."
        cf delete-stack --stack-name "$STACK"
        cf wait stack-delete-complete --stack-name "$STACK" || true
        ;;
      *) break ;;
    esac
    status=$(stack_status) || fail "could not look at his stack; nothing more was done."
  done

  case "$status" in
    CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE|IMPORT_COMPLETE)
      # His stack is made and is not changed by this: the road is its ImageSource, and a run that asks for the other
      # one is told so, never left to think it took.
      stack_road=$(cf describe-stacks --stack-name "$STACK" --query "Stacks[0].Parameters[?ParameterKey=='ImageSource'].ParameterValue" --output text 2>/dev/null || true)
      # (A stack holds its licence in its own parameters, so a licence-road stack always "has" its licence.)
      plan=$(road_plan "$stack_road" "$([ "$stack_road" = licence ] && echo 1 || echo 0)" 0 1 "$(flag01 "${JEEVES_LICENCE_FILE:-}")" "$(flag01 "${JEEVES_GHCR_TOKEN:-}")" 0)
      case "${plan%% *}" in
        both-given|ambiguous|lost-licence) fail "$(road_words "${plan%% *}")" ;;
        road-fixed) fail "$(road_words road-fixed "${plan#* }" "$([ -n "${JEEVES_LICENCE_FILE:-}" ] && echo licence || echo ghcr)")" ;;
      esac
      say "He is on the ${plan%% *} road, as he was made; I keep him there."
      say "Jeeves \"$NAME\" is already here ($status) and is left as it is."
      say "(To set up another household's Jeeves instead: JEEVES_NAME=<a new name> bash install.sh aws)"
      ;;
    NONE)
      ask_keys 0 0 0
      # His name is made into a stem both his tailnet and his bucket will take:
      # small letters, digits and single dashes, short enough (37) to leave
      # room for the rest of the bucket's name.
      stem=$(aws_stem)
      ask_settings "$(region_tz "$REGION")" jeeves "${stem:-jeeves}" ""
      TEMPLATE=$(fetch aws/jeeves-lightsail.yaml)
      # H49: a bucket for his archives alone, named after him with a few
      # random letters, for a bucket's name is taken across all of AWS. A
      # fresh name each attempt: a failed attempt's bucket is kept, never reused.
      BUCKET=${JEEVES_BACKUP_BUCKET_NAME:-${stem:-jeeves}-backups-$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n')}
      ok_bucket "$BUCKET" \
        || fail "his backup bucket may not be called '$BUCKET': 3 to 54 small letters, digits and single dashes, beginning and ending with a letter or digit."
      params="$TMP/params.json"
      ok_plan "${JEEVES_PLAN:-micro_3_0}" || fail "that Lightsail plan is not one the stack takes: micro_3_0 or small_3_0."
      # A stack parameter holds 4096 characters at most: a licence longer than that would fail the stack after everything else had passed.
      [ "$SOURCE" != licence ] || [ "${#LICENCE_STR}" -le 4096 ] || fail "that licence is longer than an AWS stack parameter holds (4096 characters); the Google road takes it, or ask for a shorter one."
      pass_param=""
      [ "$SOURCE" != licence ] || pass_param=$PASS_EFFECTIVE
      pairs=(
        "TailscaleAuthKey=$TS_KEY" "GhcrToken=$PULL" "ImageSource=$SOURCE" "Licence=$LICENCE_STR" "PassUrl=$pass_param"
        "GhcrUser=$PULL_USER" "TimeZone=$TZ_ANSWER" "TsHostname=$TS_NAME" "Plan=${JEEVES_PLAN:-micro_3_0}"
        "InstanceName=${stem:-jeeves}" "ImageTag=$IMAGE_TAG" "BackupBucketName=$BUCKET"
      )
      ( umask 077
        {
          printf '[\n'
          sep=""
          for pair in "${pairs[@]}"; do
            printf '%s  {"ParameterKey": "%s", "ParameterValue": "%s"}' "$sep" "$(json_str "${pair%%=*}")" "$(json_str "${pair#*=}")"
            sep=$',\n'
          done
          printf '\n]\n'
        } > "$params" )
      # No update may replace or delete his machine or his bucket: his memory is
  # on the one and his archives in the other.
      policy='{"Statement":[{"Effect":"Allow","Action":"Update:*","Principal":"*","Resource":"*"},{"Effect":"Deny","Action":["Update:Replace","Update:Delete"],"Principal":"*","Resource":["LogicalResourceId/Jeeves","LogicalResourceId/Backups"]}]}'
      say "Making his machine in $REGION, and his backup bucket (s3://$BUCKET). This takes a few minutes."
      cf create-stack --stack-name "$STACK" --template-body "file://$TEMPLATE" \
        --parameters "file://$params" --stack-policy-body "$policy" >/dev/null
      rm -f "$params"
      cf wait stack-create-complete --stack-name "$STACK" || true
      status=$(stack_status) || fail "could not look at his stack once made."
      [ "$status" = CREATE_COMPLETE ] \
        || fail "his stack ended as $status; see CloudFormation in the AWS console, then run this again: $AGAIN"
      ;;
    *) fail "his stack is $status, which I do not know how to finish; see CloudFormation in the AWS console." ;;
  esac
  # The machine is called what his stack says, not what this run was told: a
  # stack made before may carry another name, or the template's own.
  instance=$(cf describe-stacks --stack-name "$STACK" \
    --query "Stacks[0].Parameters[?ParameterKey=='InstanceName'].ParameterValue" --output text 2>/dev/null || true)
  # The CLI says None when the stack holds no such name.
  [[ "$instance" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ && "$instance" != None ]] || instance=jeeves
  say ""
  say "Jeeves's machine is up. A few minutes after it is first made he joins your tailnet. Then:"
  say "  Lightsail console › Instances › $instance › Connect using SSH, and run: sudo jeeves-owner-link"
  say "Open the link it shows on the phone that is to be yours, with Tailscale on."
  exit 0
}

# His stack identifies what is his. Look at everything before asking, and keep
# the machine and archives safe until a fresh snapshot is ready.
leave_aws() {
  aws_begin
  say "Looking at what Jeeves \"$NAME\" has in $REGION. Nothing is changed yet."
  local status proof machine bucket state snapshot tries i
  status=$(stack_status) || fail "could not look at his stack; nothing was changed."
  for _ in 1 2 3 4 5; do
    case "$status" in
      CREATE_IN_PROGRESS) cf wait stack-create-complete --stack-name "$STACK" || true ;;
      ROLLBACK_IN_PROGRESS) cf wait stack-rollback-complete --stack-name "$STACK" || true ;;
      DELETE_IN_PROGRESS) cf wait stack-delete-complete --stack-name "$STACK" || true ;;
      UPDATE_*IN_PROGRESS) cf wait stack-update-complete --stack-name "$STACK" || true ;;
      *) break ;;
    esac
    status=$(stack_status) || fail "could not look at his stack; nothing was changed."
  done
  if [ "$status" = NONE ]; then
    say "No stack of his ($STACK) stands in $REGION; nothing to take down."
    return 0
  fi
  case "$status" in
    CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE|IMPORT_COMPLETE|ROLLBACK_COMPLETE|CREATE_FAILED|DELETE_FAILED) ;;
    *) fail "his stack is $status; nothing was changed. See CloudFormation, then run this again: $LEAVE_AGAIN" ;;
  esac
  proof=$(cf describe-stacks --stack-name "$STACK" --query "Stacks[0].Parameters[?ParameterKey=='ImageSource'||ParameterKey=='InstanceName'].ParameterKey" --output text 2>"$ERR") \
    || { cat "$ERR" >&2; fail "could not look at his stack; nothing was changed."; }
  if [[ "$proof" != *ImageSource* || "$proof" != *InstanceName* ]]; then
    fail "a stack named $STACK stands that this installer did not make, so nothing was changed. If his Jeeves was made under another name: JEEVES_NAME=<his name> $LEAVE_AGAIN"
  fi
  # The installer names his machine after him; a stack whose machine bears
  # another household's name (JEEVES_STACK pointed elsewhere) is not his to take,
  # whatever name is typed to confirm.
  local stem owner
  stem=$(aws_stem)
  # The installer's own template names itself; a stack of the same shape made otherwise is not his.
  local made_by
  made_by=$(cf describe-stacks --stack-name "$STACK" --query "Stacks[0].Description" --output text 2>"$ERR") \
    || { cat "$ERR" >&2; fail "could not look at his stack; nothing was changed."; }
  [[ "$made_by" == "Jeeves on AWS Lightsail"* ]] \
    || fail "a stack named $STACK stands that this installer did not make, so nothing was changed. If his Jeeves was made under another name: JEEVES_NAME=<his name> $LEAVE_AGAIN"
  owner=$(cf describe-stacks --stack-name "$STACK" --query "Stacks[0].Parameters[?ParameterKey=='InstanceName'].ParameterValue" --output text 2>"$ERR") \
    || { cat "$ERR" >&2; fail "could not look at his stack; nothing was changed."; }
  [ "$owner" = "${stem:-jeeves}" ] \
    || fail "the stack $STACK was made for another household (its machine is \"$owner\", not \"${stem:-jeeves}\"), so nothing was changed. If it is his, run this again under the name it was made with: JEEVES_NAME=<his name> $LEAVE_AGAIN"
  aws_resource() { # logical id; absent is distinct from a failed look
    local found
    if found=$(cf describe-stack-resource --stack-name "$STACK" --logical-resource-id "$1" --query StackResourceDetail.PhysicalResourceId --output text 2>"$ERR"); then
      printf '%s' "$found"
    elif grep -q "Resource $1 does not exist for stack" "$ERR"; then
      return 0
    else
      cat "$ERR" >&2
      return 1
    fi
  }
  machine=$(aws_resource Jeeves) || fail "could not look at his machine; nothing was changed."
  bucket=$(aws_resource Backups) || fail "could not look at his backup bucket; nothing was changed."
  [ "$machine" != None ] || machine=""
  [ "$bucket" != None ] || bucket=""
  # CloudFormation's record of the machine outlives the machine: a leave cut off
  # after Lightsail deleted it still names it. Ask Lightsail itself; a machine it
  # does not know is gone, and nothing remains of it to snapshot.
  if [ -n "$machine" ]; then
    if ! state=$(aws lightsail get-instance-state --instance-name "$machine" --query state.name --output text --region "$REGION" 2>"$ERR"); then
      grep -q "NotFoundException" "$ERR" || { cat "$ERR" >&2; fail "could not look at his machine; nothing was changed."; }
      machine=""
    fi
  fi
  # Likewise the bucket: never promise archives kept in a bucket Lightsail no longer has.
  if [ -n "$bucket" ]; then
    if ! aws lightsail get-buckets --bucket-name "$bucket" --region "$REGION" >/dev/null 2>"$ERR"; then
      grep -q "NotFoundException" "$ERR" || { cat "$ERR" >&2; fail "could not look at his backup bucket; nothing was changed."; }
      bucket=""
    fi
  fi
  snapshot=""
  if [ -n "$machine" ]; then
    case "$machine" in [A-Za-z]*) snapshot="$machine" ;; *) snapshot="jeeves-$machine" ;; esac
    snapshot="${snapshot}-leaving-$(date -u +%Y%m%d-%H%M%S)"
    # A snapshot already under this name is not one this run made: never take it for his last.
    if aws lightsail get-instance-snapshot --instance-snapshot-name "$snapshot" --query instanceSnapshot.state --output text --region "$REGION" >/dev/null 2>"$ERR"; then
      fail "a snapshot named $snapshot already stands, and I cannot tell it for a fresh one, so nothing was changed. Wait a moment, then run this again: $LEAVE_AGAIN"
    elif ! grep -q "NotFoundException" "$ERR"; then
      cat "$ERR" >&2; fail "could not look at his snapshots; nothing was changed."
    fi
  fi
  say ""
  say "What will go:"
  say "  - his stack, $STACK, and the keys it held (the Tailscale key, the pull token or licence)"
  [ -z "$machine" ] || say "  - his machine $machine with its automatic snapshots"
  say "What will stay:"
  [ -z "$bucket" ] || say "  - his backup bucket, s3://$bucket, with every archive"
  [ -z "$snapshot" ] || say "  - a last snapshot of his machine, $snapshot, made before it goes"
  say "A small storage bill goes on until you delete what stays."
  local answer
  answer=${JEEVES_LEAVE_CONFIRM:-$(ask "Type his name ($NAME) to take him down: " "")}
  [ "$answer" = "$NAME" ] \
    || fail "I take him down only when you give me his name ($NAME), and nothing was changed. To confirm without a terminal: JEEVES_LEAVE_CONFIRM=$NAME $LEAVE_AGAIN"

  if [ -n "$bucket" ]; then
    if ! aws lightsail tag-resource --resource-name "$bucket" --tags "key=jeeves-kept,value=$STACK" --region "$REGION" >/dev/null 2>"$ERR"; then
      say "Forget will not recognise his backup bucket; delete it by hand in the Lightsail console › Storage."
    fi
  fi

  if [ -n "$machine" ]; then
    state=$(aws lightsail get-instance-state --instance-name "$machine" --query state.name --output text --region "$REGION" 2>"$ERR") \
      || { cat "$ERR" >&2; fail "could not look at his machine; nothing was taken down."; }
    if [ "$state" != stopped ]; then
      say "  stopping his machine, so it holds still while copied"
      if ! aws lightsail stop-instance --instance-name "$machine" --region "$REGION" >/dev/null 2>"$ERR"; then
        state=$(aws lightsail get-instance-state --instance-name "$machine" --query state.name --output text --region "$REGION" 2>/dev/null || true)
        [ "$state" = stopped ] || { cat "$ERR" >&2; fail "his machine could not be stopped; nothing was taken down. Run this again: $LEAVE_AGAIN"; }
      fi
    fi
    tries=$(( WAIT / (POLL > 0 ? POLL : 1) ))
    [ "$tries" -ge 1 ] || tries=1
    for ((i=0; i<tries; i++)); do
      state=$(aws lightsail get-instance-state --instance-name "$machine" --query state.name --output text --region "$REGION" 2>"$ERR") \
        || { cat "$ERR" >&2; fail "could not look at his machine while it stopped; nothing was taken down."; }
      [ "$state" != stopped ] || break
      nap 1
    done
    [ "$state" = stopped ] || fail "his machine did not stop; nothing was taken down. Run this again: $LEAVE_AGAIN"
    say "  making his last snapshot, $snapshot"
    # This run's own mark goes on the snapshot: only a snapshot bearing it is known for
    # this run's, never one another hand made under the name, even from his machine.
    local mark="$STACK:$$-$RANDOM$RANDOM-$(date -u +%s)"
    if ! aws lightsail create-instance-snapshot --instance-name "$machine" --instance-snapshot-name "$snapshot" --tags "key=jeeves-leave,value=$mark" --region "$REGION" >/dev/null 2>"$ERR"; then
      # Made though the call reported otherwise: it is ours only if it bears our mark.
      state=$(aws lightsail get-instance-snapshot --instance-snapshot-name "$snapshot" --query "instanceSnapshot.tags[?key=='jeeves-leave'].value | [0]" --output text --region "$REGION" 2>/dev/null || true)
      [ "$state" = "$mark" ] || { cat "$ERR" >&2; fail "a last snapshot of his machine could not be had, so nothing was taken down: his machine, and the household on it, are as they were. It is left stopped; start it again in the Lightsail console › Instances › $machine › Start"; }
    fi
    state=""
    for ((i=0; i<tries; i++)); do
      state=$(aws lightsail get-instance-snapshot --instance-snapshot-name "$snapshot" --query instanceSnapshot.state --output text --region "$REGION" 2>"$ERR") \
        || { cat "$ERR" >&2; fail "a last snapshot of his machine could not be had, so nothing was taken down: his machine, and the household on it, are as they were. It is left stopped; start it again in the Lightsail console › Instances › $machine › Start"; }
      [ "$state" != available ] || break
      [ "$state" != error ] || break
      nap 1
    done
    [ "$state" = available ] || fail "a last snapshot of his machine could not be had, so nothing was taken down: his machine, and the household on it, are as they were. It is left stopped; start it again in the Lightsail console › Instances › $machine › Start"
  fi
  say "  taking down his stack, $STACK"
  cf delete-stack --stack-name "$STACK" >/dev/null 2>"$ERR" || cat "$ERR" >&2
  cf wait stack-delete-complete --stack-name "$STACK" >/dev/null 2>"$ERR" || cat "$ERR" >&2
  status=$(stack_status) || fail "could not look at his stack after deletion; run this again: $LEAVE_AGAIN"
  [ "$status" = NONE ] || fail "his stack is $status; run this again: $LEAVE_AGAIN"
  say "His stack went, with the keys it held."
  [ -z "$machine" ] || say "His machine and its automatic snapshots went."
  [ -z "$bucket" ] || say "His backup bucket stayed: s3://$bucket, with every archive (Lightsail console › Storage)."
  [ -z "$snapshot" ] || say "His last snapshot stayed: $snapshot (Lightsail console › Snapshots)."
  say "A small storage bill goes on until you delete what stayed."
  say "Yours to do: in the Tailscale admin console remove his machine and revoke the key."
  [ -z "$bucket" ] || say "To bring him back, download his newest archive from the bucket and restore it at a Mac's welcome with his twelve words."
  say "When you are sure he need not come back: $FORGET_AGAIN"
}

forget_aws() {
  aws_begin
  local stem status found name mark origin state bucket snapshot answer failed=0
  local -a buckets=() snapshots=()
  stem=$(aws_stem)
  # Asked before the question and again after it: a household started under
  # this name while the question stood is never forgotten from under it.
  nothing_stands_aws() {
    status=$(stack_status) || fail "could not look at his stack; nothing was changed."
    [ "$status" = NONE ] || fail "his stack $STACK still stands, so nothing was changed. Take him down first: $LEAVE_AGAIN"
    if aws lightsail get-instance-state --instance-name "$stem" --region "$REGION" >/dev/null 2>"$ERR"; then
      fail "his machine $stem still stands, so nothing was changed. Take him down first: $LEAVE_AGAIN"
    elif ! grep -q NotFoundException "$ERR"; then
      cat "$ERR" >&2; fail "could not look at his machine; nothing was changed."
    fi
  }
  nothing_stands_aws
  found=$(aws lightsail get-buckets --query "buckets[].[name, tags[?key=='jeeves-kept'].value | [0]]" --output text --region "$REGION" 2>"$ERR") \
    || { cat "$ERR" >&2; fail "could not look at his buckets; nothing was changed."; }
  while IFS=$'\t' read -r name mark; do
    [ -z "$name" ] || [ "$mark" != "$STACK" ] || buckets+=("$name")
  done <<< "$found"
  found=$(aws lightsail get-instance-snapshots --query "instanceSnapshots[].[name, state, fromInstanceName, tags[?key=='jeeves-leave'].value | [0]]" --output text --region "$REGION" 2>"$ERR") \
    || { cat "$ERR" >&2; fail "could not look at his snapshots; nothing was changed."; }
  while IFS=$'\t' read -r name state origin mark; do
    if [[ "$name" =~ ^(jeeves-)?${stem}-leaving-[0-9]{8}-[0-9]{6}$ ]] && [ "$origin" = "$stem" ] && [[ "$mark" == "$STACK:"?* ]] && [ "$state" = available ]; then
      snapshots+=("$name")
    fi
  done <<< "$found"
  if [ "${#buckets[@]}" -eq 0 ] && [ "${#snapshots[@]}" -eq 0 ]; then
    say "There is nothing to forget for Jeeves \"$NAME\" in $REGION."
    say "A bucket or snapshot with no mark from his leave is never touched; find them at Lightsail console › Storage and › Snapshots."
    return 0
  fi
  say "This will delete exactly these things, and they cannot be brought back:"
  for bucket in "${buckets[@]}"; do say "  - his backup bucket s3://$bucket, with every archive and every earlier version in it"; done
  for snapshot in "${snapshots[@]}"; do say "  - his last snapshot $snapshot"; done
  say "Download his newest archive first if you may want him back; a Mac's Jeeves restores from it."
  answer=${JEEVES_FORGET_CONFIRM:-$(ask "Type 'forget $NAME' to forget him: " "")}
  [ "$answer" = "forget $NAME" ] || fail "type 'forget $NAME' exactly. Without a terminal: JEEVES_FORGET_CONFIRM=$(said "forget $NAME") $FORGET_AGAIN. Nothing was changed."
  nothing_stands_aws
  for snapshot in "${snapshots[@]}"; do
    aws lightsail delete-instance-snapshot --instance-snapshot-name "$snapshot" --region "$REGION" >/dev/null 2>"$ERR" || cat "$ERR" >&2
    if aws lightsail get-instance-snapshot --instance-snapshot-name "$snapshot" --region "$REGION" >/dev/null 2>"$ERR" || ! grep -q NotFoundException "$ERR"; then
      say "Could not delete: his last snapshot $snapshot"; failed=1
    else
      say "Deleted: his last snapshot $snapshot"
    fi
  done
  for bucket in "${buckets[@]}"; do
    # Its mark is read again just before it goes: a bucket retagged while the
    # question stood is no longer proved his, and stays.
    mark=$(aws lightsail get-buckets --bucket-name "$bucket" --query "buckets[0].tags[?key=='jeeves-kept'].value | [0]" --output text --region "$REGION" 2>"$ERR") || mark=""
    if [ "$mark" != "$STACK" ]; then
      say "Left alone: s3://$bucket no longer carries his leave's mark; delete it by hand once you are sure."
      continue
    fi
    aws lightsail delete-bucket --bucket-name "$bucket" --force-delete --region "$REGION" >/dev/null 2>"$ERR" || cat "$ERR" >&2
    if aws lightsail get-buckets --bucket-name "$bucket" --region "$REGION" >/dev/null 2>"$ERR" || ! grep -q NotFoundException "$ERR"; then
      say "Could not delete: his backup bucket s3://$bucket"; failed=1
    else
      say "Deleted: his backup bucket s3://$bucket"
    fi
  done
  [ "$failed" -eq 0 ] || fail "some of what he left could not be deleted (named above); run this again: $FORGET_AGAIN"
  say "Jeeves \"$NAME\" is forgotten."
  say "In the Tailscale admin console, remove his machine and revoke his key if they still stand."
}

# Each cloud is its own; a run does the one it was asked for, and only that.
case "$CLOUD" in
  gcp) case "$MODE" in leave) leave_gcp ;; forget) forget_gcp ;; *) install_gcp ;; esac ;;
  aws) case "$MODE" in leave) leave_aws ;; forget) forget_aws ;; *) install_aws ;; esac ;;
esac
