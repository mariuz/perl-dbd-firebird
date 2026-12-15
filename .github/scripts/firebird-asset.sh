#!/bin/bash
# Print the tag of the newest Firebird <major> release and the name of its
# asset matching <regex> (e.g. 'windows-x64\.zip'), separated by a space.
#
# usage: firebird-asset.sh <major> <regex>
# needs: gh (authenticated, e.g. GH_TOKEN)
set -euo pipefail

MAJOR=${1:?major version}
PATTERN=${2:?asset regex}
REPO=FirebirdSQL/firebird

TAG=$(gh release list -R "$REPO" -L 100 --exclude-drafts --exclude-pre-releases \
        --json tagName --jq '.[].tagName' | grep -E "^v${MAJOR}\.[0-9]+\.[0-9]+$" \
        | sort -V | tail -1 || true)
[ -n "$TAG" ] || { echo "no release found for Firebird $MAJOR" >&2; exit 1; }

ASSET=$(gh release view "$TAG" -R "$REPO" --json assets --jq '.assets[].name' \
        | grep -E "^Firebird-${MAJOR}\..*${PATTERN}$" | head -1 || true)
[ -n "$ASSET" ] || { echo "no asset matching $PATTERN in $REPO $TAG" >&2; exit 1; }

echo "$TAG $ASSET"
