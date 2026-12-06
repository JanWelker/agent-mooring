#!/usr/bin/env bats
# scripts/release/open-issue.sh <run-url> <trigger> <failed-jobs> with the gh
# stub (`gh issue list` prints $STUB_GH_OUT_issue_list, the open issue number).
#
#   no open "Release failed" issue               gh issue create --title "Release failed" --body <text>; its URL is printed
#   an open issue                                gh issue comment <number> --body <text>; nothing created
#   body                                         names run URL, trigger and failed jobs
#   issue search                                open issues, exact title filter in the jq expression
#   several numbers listed                       the first is used
#   wrong number of arguments                    exit 2, usage, no gh call

load helpers

setup() {
  setup_env
  oi="$REPO_ROOT/scripts/release/open-issue.sh"
  export GH_REPO=example/app
}

@test "without an open issue a new one is created and its URL printed" {
  export STUB_GH_OUT_issue_create=https://github.com/example/app/issues/9
  run "$oi" https://run.example/1 schedule "image, chart"
  [ "$status" -eq 0 ]
  [ "$output" = https://github.com/example/app/issues/9 ]
  logged_re '^gh issue list --state open --search "Release failed" in:title '
  logged_re '^gh issue create --title Release failed --body The release workflow failed\.\\n\\n- Run: https://run\.example/1\\n- Trigger: schedule\\n- Failed jobs: image, chart\\n'
  [ "$(call_count gh)" -eq 2 ]
}

@test "an open issue gets a comment" {
  export STUB_GH_OUT_issue_list=42
  run "$oi" https://run.example/2 push build
  [ "$status" -eq 0 ]
  logged_re '^gh issue comment 42 --body The release workflow failed\.\\n\\n- Run: https://run\.example/2\\n- Trigger: push\\n- Failed jobs: build\\n'
  not_logged_re '^gh issue create'
}

@test "the first of several open issues is used" {
  export STUB_GH_OUT_issue_list=$'17\n12'
  run "$oi" u t j
  logged_re '^gh issue comment 17 '
}

@test "the search takes only open issues with the exact title" {
  run "$oi" u t j
  logged_re '--json number,title --jq \.\[\] \| select\(\.title == "Release failed"\) \| \.number$'
}

@test "usage errors exit 2 without calling gh" {
  run "$oi" only two
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: open-issue.sh <run-url> <trigger> <failed-jobs>"* ]]
  run "$oi"
  [ "$status" -eq 2 ]
  [ "$(call_count gh)" -eq 0 ]
}
