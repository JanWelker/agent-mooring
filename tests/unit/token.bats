#!/usr/bin/env bats
# mooring-token and the gh and argocd wrappers that read it on every call.
#
# mooring-token:
#   token file                                   printed with a newline, exit 0
#   whitespace inside and around the token       removed
#   whitespace-only token                        exit 1, `no token for <m>` on stderr, stdout empty
#   empty file, missing file, missing directory  exit 1
#   removed token                                exit 1 after being 0 (the file is read per call)
#   rotated token                                the new value on the next call
#   no argument, empty argument, two arguments   exit 2, usage
# gh wrapper (rootfs/usr/local/bin/gh), real gh replaced by a script that prints GH_TOKEN:
#   token mounted                                GH_TOKEN is the token, arguments passed on
#   token removed                                an inherited GH_TOKEN is dropped
#   no token, nothing inherited                  GH_TOKEN unset
# argocd wrapper: the same with ARGOCD_AUTH_TOKEN.

bats_require_minimum_version 1.5.0
load helpers

setup() {
  setup_env
  tok="$REPO_ROOT/rootfs/usr/local/bin/mooring-token"
  cat >"$BATS_TEST_TMPDIR/real" <<'SH'
#!/usr/bin/env bash
echo "args=$* GH_TOKEN=${GH_TOKEN-unset} ARGOCD_AUTH_TOKEN=${ARGOCD_AUTH_TOKEN-unset}"
SH
  chmod +x "$BATS_TEST_TMPDIR/real"
  export MOORING_REAL_GH="$BATS_TEST_TMPDIR/real" MOORING_REAL_ARGOCD="$BATS_TEST_TMPDIR/real"
}

@test "prints the token" {
  token github "abc123"
  run "$tok" github
  [ "$status" -eq 0 ]
  [ "$output" = abc123 ]
}

@test "removes all whitespace, including the trailing newline of a file" {
  token github $'  ab c\t12\n3 \n'
  run "$tok" github
  [ "$status" -eq 0 ]
  [ "$output" = abc123 ]
}

@test "a whitespace-only token is no token" {
  token github $' \n\t  \n'
  run --separate-stderr "$tok" github
  [ "$status" -eq 1 ]
  [ -z "$output" ]
  [ "$stderr" = "no token for github" ]
}

@test "an empty file, a missing file and a missing directory are no token" {
  token github ""
  run "$tok" github
  [ "$status" -eq 1 ]
  run "$tok" argocd
  [ "$status" -eq 1 ]
  MOORING_TOKEN_DIR=/nonexistent run "$tok" github
  [ "$status" -eq 1 ]
}

@test "a removed token makes the next call fail, a rotated one is seen at once" {
  token github first
  run "$tok" github
  [ "$output" = first ]
  token github second
  run "$tok" github
  [ "$output" = second ]
  rm "$MOORING_TOKEN_DIR/github/token"
  run "$tok" github
  [ "$status" -eq 1 ]
}

@test "the module name selects the file" {
  token github one
  token argocd two
  run "$tok" argocd
  [ "$output" = two ]
}

@test "a usage error exits 2" {
  run "$tok"
  [ "$status" -eq 2 ]
  [[ "$output" == *"usage: mooring-token <module>"* ]]
  run "$tok" ""
  [ "$status" -eq 2 ]
  run "$tok" a b
  [ "$status" -eq 2 ]
}

@test "gh wrapper: exports the current token and passes the arguments" {
  token github tok1
  run "$REPO_ROOT/rootfs/usr/local/bin/gh" pr list
  [ "$status" -eq 0 ]
  [[ "$output" == "args=pr list GH_TOKEN=tok1 "* ]]
  token github tok2
  run "$REPO_ROOT/rootfs/usr/local/bin/gh" x
  [[ "$output" == "args=x GH_TOKEN=tok2 "* ]]
}

@test "gh wrapper: without a token an inherited GH_TOKEN is dropped" {
  GH_TOKEN=old run "$REPO_ROOT/rootfs/usr/local/bin/gh" x
  [ "$status" -eq 0 ]
  [[ "$output" == "args=x GH_TOKEN=unset "* ]]
}

@test "argocd wrapper: exports the token, drops an inherited one without it" {
  token argocd tokA
  run "$REPO_ROOT/rootfs/usr/local/bin/argocd" app list
  [[ "$output" == *"args=app list "*"ARGOCD_AUTH_TOKEN=tokA" ]]
  rm "$MOORING_TOKEN_DIR/argocd/token"
  ARGOCD_AUTH_TOKEN=old run "$REPO_ROOT/rootfs/usr/local/bin/argocd" x
  [[ "$output" == *"ARGOCD_AUTH_TOKEN=unset" ]]
}
