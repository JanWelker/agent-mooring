#!/usr/bin/env bats
# mooring-session-start (Claude Code SessionStart hook), against the source
# modules/ tree; git is a stub (rev-parse prints $STUB_GIT_OUT_rev_parse).
#
#   header                                       `Agent environment (mooring-<session>):`, default session name agent
#   github enabled, token / no token             "a token is mounted" / "no token"
#   github not enabled                           "no token" line as well
#   repos                                        per entry: cloned (at <dir>), clone still running, not cloned
#   skills enabled with repo                     clone found: commit and path; not cloned: says so; session-start.sh pulls
#   service account token                        "in-cluster service account (access: <MOORING_KUBERNETES_ACCESS>)" / "no service account token"
#   argocd                                       "configured for <server>" with a token, "no token mounted" without
#   failed status files                          "Failed start-up steps: a, b"
#   module session-start.sh                      stdout is shown, stderr dropped, a failing one does not matter
#   MOORING_WORKERS with the ssh config          "- Workers: <names>" with how to use them
#   MOORING_WORKERS without the ssh config       "- Workers: <names>; this pod has no key for them"
#   MOORING_WORKER                               "- This pod is the worker <name>"
#   neither                                      no worker line
#   always exits 0                               also with a failed library source or broken status files
#   a failed phase under a later ok phase        listed as failed
#   state version newer or not a number          "Home volume: ..." line; the modules' session-start.sh do not run

load helpers

setup() {
  setup_env
  hook="$REPO_ROOT/rootfs/usr/local/bin/mooring-session-start"
}

@test "header, GitHub and Kubernetes lines without any module" {
  run "$hook"
  [ "$status" -eq 0 ]
  [ "${lines[0]}" = "Agent environment (mooring-agent):" ]
  [[ "$output" == *"GitHub: no token; no pushes or PRs"* ]]
  [[ "$output" == *"Kubernetes: no service account token; no cluster access"* ]]
}

@test "the session name is in the header" {
  MOORING_SESSION=demo run "$hook"
  [ "${lines[0]}" = "Agent environment (mooring-demo):" ]
}

@test "a mounted GitHub token is reported when github is enabled" {
  enable github
  token github tok
  run "$hook"
  [[ "$output" == *"GitHub: a token is mounted"* ]]
}

@test "a token of a module that is not enabled does not count" {
  token github tok
  run "$hook"
  [[ "$output" == *"GitHub: no token"* ]]
}

@test "repositories: cloned, cloning, not cloned" {
  enable repos
  export MOORING_REPOS=$'acme/one\nacme/two@~/w/two\nacme/three'
  mkdir -p "$HOME/one/.git"
  export STUB_GIT_OUT_config=https://github.com/acme/one.git
  write_status repos running background
  run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"  - acme/one at $HOME/one"* ]]
  [[ "$output" == *"  - acme/two: clone still running"* ]]
  write_status repos failed background
  run "$hook"
  [[ "$output" == *"  - acme/three: not cloned (see mooring-status)"* ]]
}

@test "no repositories configured prints no repository section" {
  enable repos
  run "$hook"
  [[ "$output" != *"Repositories"* ]]
}

@test "skills: a clone is reported with its commit and updated quietly" {
  enable skills
  export MOORING_SKILLS_REPO=acme/skills STUB_GIT_OUT_rev_parse=abc1234
  export STUB_GIT_OUT_config=https://github.com/acme/skills.git STUB_GIT_OUT_symbolic_ref=main
  mkdir -p "$HOME/.agents/skills/.git"
  run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"Skills: acme/skills at abc1234 in $HOME/.agents/skills"* ]]
  logged "git -C $HOME/.agents/skills pull --ff-only -q origin main"
}

@test "skills: another repository or branch in the directory is reported, not as available" {
  enable skills
  export MOORING_SKILLS_REPO=acme/skills STUB_GIT_OUT_symbolic_ref=main
  mkdir -p "$HOME/.agents/skills/.git"
  STUB_GIT_OUT_config=https://github.com/someone/else.git run "$hook"
  [[ "$output" == *"is a checkout of someone/else, not acme/skills; not updated"* ]]
  [[ "$output" != *"Skills: acme/skills at"* ]]
  STUB_GIT_OUT_config=https://github.com/acme/skills.git MOORING_SKILLS_REF=dev run "$hook"
  [[ "$output" == *"is not on dev; not updated"* ]]
  [ "$(grep -c pull "$STUB_LOG" || true)" -eq 0 ]
}

@test "repositories: another repository, a plain directory and a duplicate destination are reported" {
  enable repos
  export MOORING_REPOS=$'acme/one\nacme/two\nacme/three@~/w\nother/one'
  mkdir -p "$HOME/one/.git" "$HOME/two"
  STUB_GIT_OUT_config=https://github.com/x/y.git run "$hook"
  [[ "$output" == *"acme/one: $HOME/one is a checkout of x/y, not this repository"* ]]
  [[ "$output" == *"acme/two: $HOME/two exists but is not a git checkout"* ]]
  [[ "$output" == *"other/one: not used; $HOME/one is already the destination of acme/one"* ]]
  [[ "$output" != *"acme/one at"* ]]
}

@test "skills: a missing clone is reported" {
  enable skills
  export MOORING_SKILLS_REPO=acme/skills MOORING_SKILLS_PATH=~/sk
  run "$hook"
  [[ "$output" == *"Skills: acme/skills not cloned into $HOME/sk (see mooring-status)"* ]]
  [ "$(call_count git)" -eq 0 ]
}

@test "the service account token is reported with the access level" {
  mkdir -p "$MOORING_SERVICEACCOUNT_DIR"
  echo jwt >"$MOORING_SERVICEACCOUNT_DIR/token"
  MOORING_KUBERNETES_ACCESS=reader run "$hook"
  [[ "$output" == *"Kubernetes: in-cluster service account (access: reader)"* ]]
  run "$hook"
  [[ "$output" == *"(access: unknown)"* ]]
}

@test "argocd: with and without a token" {
  enable argocd
  export MOORING_ARGOCD_SERVER=argocd.example.com
  run "$hook"
  [[ "$output" == *"Argo CD: no token mounted"* ]]
  token argocd t
  run "$hook"
  [[ "$output" == *"Argo CD: argocd CLI configured for argocd.example.com"* ]]
}

@test "failed steps are listed" {
  write_status a failed fetch x
  write_status b ok configure
  write_status c failed background y
  run "$hook"
  [[ "$output" == *"Failed start-up steps: a, c (run mooring-status)"* ]]
}

@test "no failure line when nothing failed" {
  write_status b ok configure
  run "$hook"
  [[ "$output" != *"Failed start-up steps"* ]]
}

@test "a module's session-start.sh may print for the agent; its failure is ignored" {
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  mkdir -p "$MOORING_MODULES_DIR/noisy" "$MOORING_MODULES_DIR/broken"
  printf 'echo "hint for the agent"\necho "debug" >&2\n' >"$MOORING_MODULES_DIR/noisy/session-start.sh"
  printf 'exit 9\n' >"$MOORING_MODULES_DIR/broken/session-start.sh"
  enable broken noisy
  run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"hint for the agent"* ]]
  [[ "$output" != *debug* ]]
  [[ "$output" == *"Agent environment"* ]]
}

@test "unreadable status files do not stop it" {
  mkdir -p "$MOORING_STATUS_DIR"
  echo garbage >"$MOORING_STATUS_DIR/x.json"
  run "$hook"
  [ "$status" -eq 0 ]
}

@test "workers: the session's pod lists them by name" {
  mkdir -p "$MOORING_RUN_DIR"
  echo '# ssh config' >"$MOORING_RUN_DIR/ssh_config"
  MOORING_WORKERS="magni.ssh.example.com modi.ssh.example.com" run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Workers: magni, modi. "* ]]
  [[ "$output" == *"ssh <name> <command>"* ]]
  [[ "$output" == *"rex -S <name> run"* ]]
  [[ "$output" != *"no key for them"* ]]
}

@test "workers: without the ssh config the pod says it has no key" {
  MOORING_WORKERS="magni.ssh.example.com modi.ssh.example.com" run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Workers: magni, modi; this pod has no key for them (workers.ssh)"* ]]
}

@test "workers: a worker says which one it is" {
  MOORING_WORKER=magni run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- This pod is the worker magni; it is stopped when it is idle"* ]]
  [[ "$output" != *"- Workers:"* ]]
}

@test "workers: no worker line without workers" {
  run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" != *"Workers"* ]]
  [[ "$output" != *"This pod is the worker"* ]]
}

@test "a failed phase is listed although a later phase passed" {
  bash -c '. "$MOORING_LIB"; MOORING_PHASE=configure status_end a failed 1 x; MOORING_PHASE=background status_end a ok 0 ""'
  run "$hook"
  [[ "$output" == *"Failed start-up steps: a (run mooring-status)"* ]]
}

@test "an unsupported state version is reported and no session-start.sh runs" {
  export MOORING_MODULES_DIR="$BATS_TEST_TMPDIR/modules"
  mkdir -p "$MOORING_MODULES_DIR/noisy" "$HOME/.mooring"
  printf 'echo "hint for the agent"\n' >"$MOORING_MODULES_DIR/noisy/session-start.sh"
  enable noisy
  echo 7 >"$HOME/.mooring/state-version"
  run "$hook"
  [ "$status" -eq 0 ]
  [[ "$output" == *"- Home volume: PVC state version 7 is not supported by this image (state version 1)"* ]]
  [[ "$output" != *"hint for the agent"* ]]
  echo 1 >"$HOME/.mooring/state-version"
  run "$hook"
  [[ "$output" != *"Home volume"* ]]
  [[ "$output" == *"hint for the agent"* ]]
}
