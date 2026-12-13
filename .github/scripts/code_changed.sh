#!/usr/bin/env bash
# Prints code=true to $GITHUB_OUTPUT when the change touches a file that is not Markdown, outside
# .github/ or in .github/workflows/ or .github/scripts/ (CI itself), else code=false. The
# workflow skips its jobs on code=false. GitHub counts a skipped job as passed, so a required
# check never waits on it. Needs a checkout with the full history.
#
# When the change cannot be worked out (a manual run, a new branch, a commit the checkout does
# not have), it prints code=true: every job runs.
set -euo pipefail

out=${GITHUB_OUTPUT:-/dev/stdout}
zero=0000000000000000000000000000000000000000

case "${EVENT:?}" in
pull_request) range="${BASE:?}...${HEAD:?}" ;;
merge_group) range="${BASE:?}..${HEAD:?}" ;;
push)
	if [ "${BASE:-$zero}" = "$zero" ]; then
		echo "code=true" >>"$out"
		exit 0
	fi
	range="${BASE}..${HEAD:?}"
	;;
*)
	echo "code=true" >>"$out"
	exit 0
	;;
esac

if ! files=$(git diff --name-only "$range"); then
	echo "::warning::cannot list the files changed in $range: running every job"
	echo "code=true" >>"$out"
	exit 0
fi

echo "Changed files in $range:"
printf '%s\n' "$files"
if grep -qvE '(^\.github/|\.md$)' <<<"$files" || grep -qE '^\.github/(workflows|scripts)/' <<<"$files"; then
	echo "code=true" >>"$out"
else
	echo "Only Markdown or .github/ files changed: skipping the jobs"
	echo "code=false" >>"$out"
fi
