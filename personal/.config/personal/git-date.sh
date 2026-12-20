#!/usr/bin/env bash

# Source to define git-date, or execute this file directly. Requires GNU date.
git-date() (
    # Keep helpers, variables and signal handlers out of the calling shell.
    trap 'printf "\nCancelled.\n" >&2; exit 130' INT

    _git_date_error() { printf 'git-date: %s\n' "$*" >&2; }
    _git_date_read() {
        printf '%s' "$1"
        if ! read -r "$2"; then
            printf '\nCancelled.\n' >&2
            exit 130
        fi
    }

    local amend=false marker head current index_tree current_tree staged today
    local value day hour minute suffix time timestamp message answer repository branch
    local -a commit_args=(commit)
    while (( $# )); do
        case "$1" in
            --amend) amend=true ;;
            -h|--help)
                printf '%s\n' 'Usage: git-date [--amend]' \
                    'Interactively create a dated commit, or amend HEAD metadata.' \
                    '  --amend  Preserve committed files and staged changes.'
                return 0 ;;
            *) _git_date_error "Unknown argument: $1"; return 2 ;;
        esac
        shift
    done

    if [[ $(git rev-parse --is-inside-work-tree 2>/dev/null) != true ]]; then
        _git_date_error 'Run git-date inside a Git working tree.'; return 1
    fi
    for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply sequencer; do
        marker=$(git rev-parse --git-path "$marker") || return 1
        if [[ -e $marker ]]; then
            _git_date_error 'Finish the current merge, rebase, cherry-pick, or revert first.'; return 1
        fi
    done
    head=$(git rev-parse --verify HEAD 2>/dev/null) || head=''
    if $amend && [[ -z $head ]]; then
        _git_date_error 'There is no existing commit to amend.'; return 1
    fi
    if ! $amend; then
        if git diff --cached --quiet; then
            _git_date_error 'No staged changes. Stage files with git add first.'; return 1
        else
            staged=$?
            if (( staged != 1 )); then
                _git_date_error 'Could not inspect staged changes.'; return 1
            fi
        fi
    fi
    index_tree=$(git write-tree) || return 1
    today=$(date +%F) || return 1

    while true; do
        _git_date_read 'Date (dd/mm/yyyy, today, yesterday, Nd, Nw): ' value
        value=${value,,}
        day=''
        case "$value" in
            today) day=$today ;;
            yesterday) day=$(TZ=UTC0 date -d "$today 1 day ago" +%F) || return 1 ;;
            *)
                if [[ $value =~ ^([0-9]+)([dw])$ ]]; then
                    suffix=days
                    [[ ${BASH_REMATCH[2]} == w ]] && suffix=weeks
                    day=$(TZ=UTC0 date -d "$today ${BASH_REMATCH[1]} $suffix ago" +%F 2>/dev/null) || day=''
                elif [[ $value =~ ^([0-9]{2})/([0-9]{2})/([0-9]{4})$ ]]; then
                    day="${BASH_REMATCH[3]}-${BASH_REMATCH[2]}-${BASH_REMATCH[1]}"
                    day=$(TZ=UTC0 date -d "$day" +%F 2>/dev/null) || day=''
                fi ;;
        esac
        if [[ $day =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && $day != 0000-* ]]; then
            break
        fi
        printf 'Invalid input: Use a valid dd/mm/yyyy, today, yesterday, Nd, or Nw.\n'
    done

    while true; do
        _git_date_read 'Time [13:00] (HH:MM or 1pm): ' value
        value=${value,,}
        value=${value:-13:00}
        hour=-1 minute=0
        if [[ $value =~ ^([0-9]{1,2}):([0-9]{2})$ ]]; then
            hour=$((10#${BASH_REMATCH[1]}))
            minute=$((10#${BASH_REMATCH[2]}))
        elif [[ $value =~ ^([0-9]{1,2})(:([0-9]{2}))?[[:space:]]*(am|pm)$ ]]; then
            hour=$((10#${BASH_REMATCH[1]}))
            minute=$((10#${BASH_REMATCH[3]:-00}))
            suffix=${BASH_REMATCH[4]}
            if (( hour >= 1 && hour <= 12 )); then
                hour=$((hour % 12))
                [[ $suffix == pm ]] && hour=$((hour + 12))
            else
                hour=-1
            fi
        fi
        if (( hour >= 0 && hour <= 23 && minute <= 59 )); then
            printf -v time '%02d:%02d' "$hour" "$minute"
            break
        fi
        printf 'Invalid input: Use HH:MM (24-hour), or 1pm or 1:30pm.\n'
    done
    timestamp=$(date -d "$day $time" '+%Y-%m-%dT%H:%M:%S%:z' 2>/dev/null) || {
        _git_date_error 'Invalid local date/time; it may fall in a daylight-saving transition.'; return 1
    }
    if [[ ${timestamp:0:16} != "${day}T${time}" ]]; then
        _git_date_error 'That local time does not exist because of a daylight-saving transition.'; return 1
    fi
    message=''
    while [[ -z $message ]]; do
        _git_date_read 'Commit message: ' message
        [[ -n $message ]] || printf 'A commit message is required.\n'
    done

    repository=$(git rev-parse --show-toplevel) || return 1
    branch='(initial commit)'
    if [[ -n $head ]]; then
        branch=$(git rev-parse --abbrev-ref HEAD) || return 1
    fi
    printf '\nCommit summary\nRepository: %s\nBranch: %s\n' "$repository" "$branch"
    if $amend; then
        printf 'Action: Amend latest commit (preserve files)\nCommit: %s\n' "$head"
    else
        printf 'Action: Create new commit from staged changes\n'
    fi
    printf 'Author and committer date: %s (local time)\nMessage: %s\n' "$timestamp" "$message"
    if $amend; then
        printf '%s\n' 'Existing commit files and currently staged changes will be preserved.' \
            'Amending replaces the commit ID; no push will be performed.'
    else
        git diff --cached --stat --no-renames || return 1
    fi
    _git_date_read $'\nProceed? [y/N]: ' answer
    case "${answer,,}" in
        y|yes) ;;
        *) printf 'Cancelled.\n'; return 0 ;;
    esac

    current=$(git rev-parse --verify HEAD 2>/dev/null) || current=''
    current_tree=$(git write-tree) || return 1
    if [[ $current != "$head" || $current_tree != "$index_tree" ]]; then
        _git_date_error 'HEAD or staged changes changed during the prompts. Run git-date again.'; return 1
    fi
    $amend && commit_args+=(--amend --only)
    GIT_AUTHOR_DATE=$timestamp GIT_COMMITTER_DATE=$timestamp \
        git "${commit_args[@]}" --date "$timestamp" -m "$message"
)

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    git-date "$@"
fi
