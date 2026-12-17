#!/usr/bin/env bash
#
# BaoCode 2: build this checkout and put the app in
# /Applications/BaoCode 2.app; --merge-upstream takes what changed first.
#
#   tool/sync_custom.sh                 build this checkout as it is
#   tool/sync_custom.sh --merge-upstream  take what upstream has first
#   tool/sync_custom.sh --tests         run the whole test suite first
#   tool/sync_custom.sh --build-only    build and package, do not install
#   tool/sync_custom.sh --stash         stash uncommitted changes while merging
#   tool/sync_custom.sh --force         rebuild even when upstream is unchanged
#   tool/sync_custom.sh --carry-remote  put the remote server's builds in
#                                       the app instead of reusing the
#                                       published one
#   tool/sync_custom.sh --install-only  install what is built already, and
#                                       nothing else (tool/in_app_update.sh)
#
# The merge is a normal merge, not a rebase: the branch may already be
# pushed. A conflict stops before anything is built or installed. Only the
# app's update merges: a build by hand keeps the version it is on.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# The app launches updates with a minimal PATH; keep Codex reachable there.
export PATH="/opt/homebrew/bin:$PATH"

# This machine's signing identity, if it has one: signing every build with
# the same certificate keeps the app's privacy grants (macOS TCC) across
# rebuilds. Not kept in the repository (tool/custom-signing.env).
if [ -f "$ROOT/tool/custom-signing.env" ]; then
  # shellcheck disable=SC1091
  . "$ROOT/tool/custom-signing.env"
fi

# create-dmg's window, laid out in Finder, pops up at whoever is using the
# machine; a local build skips it (BAOCODE_DMG_PRETTY=1 brings it back).
export BAOCODE_DMG_PRETTY="${BAOCODE_DMG_PRETTY:-0}"

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/baocode-dev/baocode.git}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-main}"
DEST="${BAOCODE2_APP:-/Applications/BaoCode 2.app}"
BACKUP_DIR="${BAOCODE2_BACKUP_DIR:-/private/tmp}"
BUNDLE_ID="dev.baocode.desktop.baocode2"

INSTALL=1
RUN_TESTS=0
STASH=0
FORCE=0
CARRY_REMOTE=0
INSTALL_ONLY=0
MERGE_UPSTREAM=0

usage() {
  sed -n '3,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

for argument in "$@"; do
  case "$argument" in
    --no-install|--build-only) INSTALL=0 ;;
    --no-tests) RUN_TESTS=0 ;;
    --tests) RUN_TESTS=1 ;;
    --merge-upstream) MERGE_UPSTREAM=1 ;;
    --stash) STASH=1 ;;
    --force) FORCE=1 ;;
    --carry-remote) CARRY_REMOTE=1 ;;
    --install-only) INSTALL_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $argument" >&2; usage >&2; exit 1 ;;
  esac
done

if ! command -v flutter >/dev/null 2>&1; then
  for candidate in \
    /Volumes/MacMini/tools/flutter/bin \
    "$HOME/flutter/bin" \
    /opt/homebrew/bin; do
    if [ -x "$candidate/flutter" ]; then
      PATH="$candidate:$PATH"
      break
    fi
  done
fi
# The build's other tools, whatever shell ran it: create-dmg (Homebrew),
# the gems ruby keeps in the user's directory, and cargo's.
gem_bin=""
if command -v ruby >/dev/null 2>&1; then
  gem_bin="$(ruby -e 'print Gem.user_dir' 2>/dev/null)/bin"
fi
for extra in /opt/homebrew/bin "$gem_bin" "$HOME/.cargo/bin"; do
  [ -n "$extra" ] || continue
  case ":$PATH:" in
    *":$extra:"*) ;;
    *) [ -d "$extra" ] && PATH="$PATH:$extra" ;;
  esac
done

for command in git flutter dart; do
  if ! command -v "$command" >/dev/null 2>&1; then
    echo "Cannot find $command. Set PATH, or FLUTTER's bin, and try again." >&2
    exit 1
  fi
done

if [ -z "${DEVELOPER_DIR:-}" ]; then
  for xcode in \
    /Volumes/MacMini/Applications/Xcode.app \
    /Volumes/MacMini/AppPorts.noindex/Xcode.app; do
    if [ -d "$xcode/Contents/Developer" ]; then
      export DEVELOPER_DIR="$xcode/Contents/Developer"
      break
    fi
  done
fi

export FLUTTER_SUPPRESS_ANALYTICS=true

cd "$ROOT"

# Remember how we resolve an upstream conflict, and reuse that resolution
# when the same conflict comes back. A conflict never seen before still
# fails cleanly: no guessing at what a custom feature should mean.
git config rerere.enabled true
git config rerere.autoupdate true

# Forget resolutions from earlier attempts. A bad auto-resolution would
# otherwise be replayed as trusted history on every update.
if [ -d .git/rr-cache ]; then
  find .git/rr-cache -mindepth 1 -maxdepth 1 -type d -exec rm -rf {} +
fi

install_built() {
  source_app="$ROOT/build/macos/thin/arm64/BaoCode.app"
  if [ ! -d "$source_app" ]; then
    echo "The arm64 build was not made: $source_app is missing." >&2
    exit 5
  fi

  built_id="$(/usr/libexec/PlistBuddy \
    -c 'Print :CFBundleIdentifier' \
    "$source_app/Contents/Info.plist")"
  if [ "$built_id" != "$BUNDLE_ID" ]; then
    echo "The build has bundle identifier $built_id, not $BUNDLE_ID." >&2
    exit 6
  fi

  dmg="$(ls -t "$ROOT"/build/installers/BaoCode-*-arm64.dmg 2>/dev/null | head -1)"
  echo "==> Built${dmg:+: $dmg}"

  if [ "$INSTALL" = 0 ]; then
    exit 0
  fi

  if pgrep -f "$DEST/Contents/MacOS" >/dev/null 2>&1; then
    echo "BaoCode 2 is running. Quit it, then run this script again," >&2
    echo "or use --build-only to leave the new build ready in build/." >&2
    exit 7
  fi

  stamp="$(date +%Y%m%d-%H%M%S)"
  backup="$BACKUP_DIR/BaoCode-2-previous-$stamp.app"
  if [ -e "$DEST" ]; then
    mv "$DEST" "$backup"
    echo "==> Previous version: $backup"
  fi

  if ! ditto "$source_app" "$DEST"; then
    if [ -e "$backup" ]; then mv "$backup" "$DEST"; fi
    echo "Could not copy the new build; the previous version is back." >&2
    exit 8
  fi

  touch "$DEST"
  register=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  if [ -x "$register" ]; then
    "$register" -f "$DEST" || true
  fi

  echo "==> Installed $DEST"
}

if [ "$INSTALL_ONLY" = 1 ]; then
  install_built
  exit 0
fi

restore_stash() { :; }

# The version this build has is the one in pubspec.yaml: a build by hand
# changes nothing. Taking what upstream has — and with it a new version —
# is the app's own update (tool/in_app_update.sh), which asks for it.
if [ "$MERGE_UPSTREAM" = 1 ]; then
  if [ -n "$(git status --porcelain)" ]; then
    if [ "$STASH" = 1 ]; then
      stamp="$(date +%Y%m%d-%H%M%S)"
      git stash push --include-untracked --message "baocode2-sync-$stamp"
      STASHED=1
      restore_stash() {
        if [ "${STASHED:-0}" = 1 ] && git stash pop; then
          STASHED=0
        fi
      }
    else
      echo "The working tree has uncommitted changes:" >&2
      git status --short >&2
      echo "" >&2
      echo "Commit them, or run with --stash to carry them across the merge." >&2
      exit 2
    fi
  fi

  trap 'if [ "${STASHED:-0}" = 1 ]; then echo "Your changes are still in \`git stash list\`." >&2; fi' EXIT

  echo "==> Fetching upstream ($UPSTREAM_URL $UPSTREAM_BRANCH)"
  git fetch --no-tags "$UPSTREAM_URL" "$UPSTREAM_BRANCH"
  upstream="$(git rev-parse FETCH_HEAD)"

  if [ "$FORCE" = 0 ] && git merge-base --is-ancestor "$upstream" HEAD; then
    echo "Upstream has nothing new. Use --force to rebuild anyway."
    restore_stash
    STASHED=0
    exit 0
  fi

  echo "==> Merging upstream into $(git branch --show-current)"
  # A fork that never took the upstream's history (unrelated roots) is merged
  # once; after that the two share it.
  merge_flags=(--no-edit)
  if ! git merge-base HEAD "$upstream" >/dev/null 2>&1; then
    merge_flags+=(--allow-unrelated-histories)
  fi
  if ! git merge "${merge_flags[@]}" "$upstream"; then
    conflicts="$(git diff --name-only --diff-filter=U || true)"
    if [ -n "$conflicts" ] && command -v codex >/dev/null 2>&1; then
      echo "==> Asking Codex to resolve: $conflicts"
      prompt="Resolve the current Git merge conflicts in this checkout. Only edit the files listed by 'git diff --name-only --diff-filter=U'. Preserve both upstream's changes and this branch's custom features (BaoCode 2 identity, Git menu, inline blame, rz/sz, source updates), including imports and types those features require. Remove every conflict marker. If a semantic choice is unclear, exit nonzero without committing. Do not run git commands, tests, builds, or analyzers; the calling script verifies and stages the result."
      analysis=""
      resolved=0
      for attempt in 1 2; do
        if [ -n "$analysis" ]; then
          echo "==> Asking Codex to fix analysis errors (attempt $attempt)"
          prompt="The previous conflict resolution failed Flutter analysis with these errors:\n$analysis\nFix them without losing either upstream's changes or BaoCode 2's custom features. Only edit these conflicted files: $conflicts. Do not run git commands, tests, builds, or analyzers; the calling script verifies the result."
        fi
        if ! codex exec --ephemeral -C "$ROOT" -s workspace-write "$prompt"; then
          echo "Codex could not resolve the conflicts safely." >&2
          break
        fi
        if git grep -n -E '^(<<<<<<<|=======|>>>>>>>)' -- $conflicts >/dev/null 2>&1; then
          echo "Codex left conflict markers behind." >&2
          break
        fi
        git add -- $conflicts
        remaining="$(git diff --name-only --diff-filter=U || true)"
        if [ -n "$remaining" ]; then
          echo "Codex left conflicts unresolved: $remaining" >&2
          break
        fi
        if analysis="$(flutter analyze lib test 2>&1)"; then
          echo "==> Codex resolved the merge conflicts"
          resolved=1
          break
        fi
        echo "$analysis" >&2
      done
      if [ "$resolved" != 1 ]; then
        echo "Codex's conflict resolution failed verification." >&2
        git merge --abort || true
        restore_stash
        STASHED=0
        trap - EXIT
        exit 3
      fi
    else
      git merge --abort || true
      echo "" >&2
      echo "Upstream conflicts with the local changes; nothing was built." >&2
      echo "Conflicts left in the working tree:" >&2
      printf '%s\n' "$conflicts" >&2
      echo "The checkout is back to its previous commit; BaoCode 2 keeps running." >&2
      restore_stash
      STASHED=0
      trap - EXIT
      exit 3
    fi
  fi

  restore_stash
  if [ "${STASHED:-0}" = 1 ]; then
    echo "The merge is done, but restoring your changes conflicted." >&2
    echo "Resolve it by hand; they are still in \`git stash list\`." >&2
    exit 4
  fi
else
  echo "==> Building this checkout as it is (no upstream merge)"
fi

if [ "$RUN_TESTS" = 1 ]; then
  echo "==> Testing"
  flutter test --reporter compact
fi

echo "==> Building"
# The remote server's build is not published for a custom build. Reuse the
# one published for this release: the original app's, when it is the same
# release, else the one reused last time, else the newest published that
# speaks this build's protocol. Only when none is published does the app
# carry its own, so a release tagged before its artifacts are up still
# builds; --carry-remote asks for that by hand.
remote_flags=(--carry-remote)
remembered="$HOME/Library/Application Support/BaoCode2/remote-version"
protocol=""
version_in() {
  if [ -f "$1" ]; then awk 'NR == 1 { print $1 }' "$1"; fi
}
# The protocol an app and its server speak (packages/bao_remote/lib/src/
# protocol.dart). A server published for the same version is reused only
# while this is the one it was reused at: a commit that changed it changed
# what the two may say, version number or no.
protocol_of() {
  git show "$1:packages/bao_remote/lib/src/protocol.dart" 2>/dev/null |
    sed -n 's/.*static const version = \([0-9][0-9]*\).*/\1/p' | head -1
}
# A published server's VERSION ends in a build hash, not a source commit.
# Find the source commit by the app version it released, then read that
# commit's protocol.
protocol_of_release() {
  local release="${1%%-*}" base build pubspec_version rev protocol
  base="${release%.*}"
  build="${release##*.}"
  pubspec_version="$base+$build"
  while read -r rev; do
    protocol="$(git show "$rev:pubspec.yaml" 2>/dev/null |
      sed -n 's/^version:[[:space:]]*\([^[:space:]]*\).*/\1/p' | head -1)"
    if [ "$protocol" = "$pubspec_version" ]; then
      local found
      found="$(protocol_of "$rev")"
      # The same version can hold an unreleased protocol bump (our merge of
      # a post-release upstream commit). The published server was built at
      # the release commit, so keep looking for that version's release.
      if [ "$found" != "$(protocol_of HEAD)" ]; then
        echo "$found"
        return
      fi
    fi
  done < <(git log --all --format='%H' -- pubspec.yaml)
  protocol_of HEAD
}
if [ "$CARRY_REMOTE" = 0 ]; then
  app_version="$(sed -n 's/^version:[[:space:]]*//p' pubspec.yaml | head -1)"
  release_prefix="${app_version%%+*}"
  release_build="${app_version#*+}"
  [ "$release_build" = "$app_version" ] && release_build=0
  wanted="${release_prefix}.${release_build}"
  protocol="$(protocol_of HEAD)"
  remembered_version=""
  remembered_protocol=""
  if [ -f "$remembered" ]; then
    read -r remembered_version remembered_protocol <"$remembered" || true
  fi
  published_version=""
  # A version upstream tags is not served until its artifacts are published:
  # fetch_remote_server takes servers.json and checks every file is there
  # before the version is trusted, so a tag without its builds is skipped.
  for candidate in \
    "$(version_in /Applications/BaoCode.app/Contents/Resources/remote/VERSION)" \
    "$(version_in build/remote-release/VERSION)" \
    "$(version_in "$remembered")"; do
    [ -n "$candidate" ] || continue
    [ "${candidate%%-*}" = "$wanted" ] || continue
    candidate_protocol=""
    if [ "$candidate" = "$remembered_version" ]; then
      candidate_protocol="$remembered_protocol"
    fi
    [ -n "$candidate_protocol" ] || candidate_protocol="$(protocol_of_release "$candidate")"
    if [ -n "$protocol" ] && [ "$candidate_protocol" != "$protocol" ]; then
      echo "  Remote server: $candidate speaks protocol ${candidate_protocol:-?}, not $protocol; not reused" >&2
      continue
    fi
    if dart run tool/fetch_remote_server.dart "$candidate" \
      --out build/remote-release >/dev/null 2>&1; then
      published_version="$candidate"
      break
    fi
    echo "  Remote server: $candidate is not served; not reused" >&2
  done
  # None names this release: ask what is published now (a release published
  # after this app's own builds, say), rather than carrying for nothing. A
  # server of another release is taken while it speaks this build's protocol.
  if [ -z "$published_version" ]; then
    echo "  Remote server: asking dl.baocode.dev for the newest published"
    if dart run tool/fetch_remote_server.dart latest \
      --out build/remote-release >/dev/null 2>&1; then
      candidate="$(version_in build/remote-release/VERSION)"
      if [ -n "$candidate" ] && [ -n "$protocol" ] &&
        [ "$(protocol_of_release "$candidate")" = "$protocol" ]; then
        published_version="$candidate"
      fi
    fi
  fi
  if [ -z "$published_version" ]; then
    echo "  No published remote server speaks protocol ${protocol:-?}:" \
      "carrying this build's own" >&2
    remote_flags=(--carry-remote)
  else
    echo "  Remote server: reusing $published_version"
    remote_flags=(--remote-release "$published_version")
  fi
fi
if ! dart run tool/build_macos.dart "${remote_flags[@]}"; then
  if [ "${remote_flags[0]}" != --remote-release ]; then
    exit 1
  fi
  # Published once, gone now (or never for this build): carry our own.
  echo "  ${remote_flags[1]} is not served; carrying this build's own" >&2
  remote_flags=(--carry-remote)
  dart run tool/build_macos.dart "${remote_flags[@]}"
fi
if [ "${remote_flags[0]}" = --remote-release ]; then
  mkdir -p "$(dirname "$remembered")"
  printf '%s %s\n' "${remote_flags[1]}" "$protocol" >"$remembered"
elif [ -f "$remembered" ]; then
  # Carried our own: nothing published was reused, so what was remembered
  # names an older release and would only be looked at again to be refused.
  rm -f "$remembered"
fi

# create-dmg mounts a staging image to lay its window out; one it leaves
# mounted keeps a Finder window around, which pops up beside the app.
for mounted in /Volumes/dmg.*; do
  [ -d "$mounted" ] || continue
  hdiutil detach "$mounted" -force >/dev/null 2>&1 || true
done

install_built
