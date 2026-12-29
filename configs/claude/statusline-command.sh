#!/bin/bash

# Claude Code footer. It stays on the left, because Claude Code shows its own notices on the right of the same row.

IFS=$'\x1f' read -r model effort cwd used cost five week < <(jq -r '
  def pct: if . == null then "" else "\(round)%" end;
  [ (.model.display_name // "" | sub(" *\\(.*context\\)$"; "")),
    .effort.level,
    (.workspace.current_dir // .cwd),
    (.context_window | if . == null then "" else .used_percentage // 0 | round end),
    .cost.total_cost_usd,
    (.rate_limits.five_hour.used_percentage | pct),
    (.rate_limits.seven_day.used_percentage | pct)
  ] | map(. // "" | tostring) | join("\u001f")')

text=$'\033[38;2;255;215;215m' grey=$'\033[38;2;160;160;160m' yellow=$'\033[38;2;246;193;119m' red=$'\033[38;2;235;111;146m' reset=$'\033[0m'
line="" width=0

add() {
  [[ -n "$1" ]] || return
  [[ -z "$line" ]] || { line+=" ${grey}·${reset} "; width=$((width + 3)); }
  line+="${2:-$text}$1${reset}"
  width=$((width + ${#1}))
}

branch=""
# untracked files and ahead counts are slow in a large repository
if status="$(git -C "$cwd" --no-optional-locks status --porcelain --branch --no-ahead-behind --untracked-files=no 2>/dev/null)"; then
  branch="${status%%$'\n'*}"
  branch="${branch#\#\# }"
  branch="${branch#No commits yet on }"
  branch="${branch%%...*}"
  [[ "$branch" != "HEAD (no branch)" ]] || branch="$(git -C "$cwd" rev-parse --short HEAD 2>/dev/null)"
  [[ "$status" != *$'\n'* ]] || branch+="*"
fi

context="" context_color="$text"
if [[ -n "$used" ]]; then
  # this is a share of the auto-compact window, which can be smaller than the context window of the model
  context="context ${used}%"
  ((used < 70)) || context_color="$yellow"
  ((used < 90)) || context_color="$red"
fi

# a subscription has rate limits, and its list-price cost is not a bill
if [[ -n "$five$week" ]]; then
  spend="${five:+5h $five}${five:+${week:+ }}${week:+7d $week}"
else
  printf -v spend '$%.2f' "${cost:-0}"
fi

build() {
  line="" width=0
  add "$(hostname -s)"
  add "$1"
  add "$branch"
  add "$model${effort:+ $effort}"
  add "$context" "$context_color"
  add "$spend"
}

# bash 3.2 keeps quotes that are inside the replacement
tilde='~'
directory="${cwd/#$HOME/$tilde}"
build "$directory"
((width <= ${COLUMNS:-120} - 4)) || build "${directory##*/}"
printf '%s\n' "$line"
