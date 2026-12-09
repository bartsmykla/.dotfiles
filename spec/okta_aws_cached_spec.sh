#!/usr/bin/env bash
# shellcheck disable=SC2292  # ShellSpec uses [ ] intentionally for POSIX compliance
# shellcheck disable=SC2296  # $SHELLSPEC_PROJECT_ROOT is a ShellSpec built-in variable

Describe 'okta-aws-cached'
    setup() {
        DOTFILES_PATH="${SHELLSPEC_PROJECT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
        export WRAPPER="${DOTFILES_PATH}/nix/modules/home/okta-aws-cached.sh"
        TEST_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/okta-aws-cached-spec.XXXXXX")
        export TEST_ROOT XDG_CACHE_HOME="${TEST_ROOT}/cache"
        mkdir -p "${TEST_ROOT}/bin"
        # The fake answers "stale" until run number FAKE_ACCEPT_ON, and records
        # each run's arguments so the step-up retry can be checked.
        cat >"${TEST_ROOT}/bin/okta-aws-cli" <<'FAKE'
#!/usr/bin/env bash
runs=$(($(cat "$TEST_ROOT/runs" 2>/dev/null || echo 0) + 1))
echo "$runs" >"$TEST_ROOT/runs"
printf '%s\n' "$@" >"$TEST_ROOT/args.$runs"
if ((runs < FAKE_ACCEPT_ON)); then
  echo "Cached access token appears to be stale, removing token and retrying device authorization ..." >&2
  exec sleep 30
fi
echo "export AWS_ACCESS_KEY_ID=AKIDSPEC"
echo "export AWS_SECRET_ACCESS_KEY=secret"
echo "export AWS_SESSION_TOKEN=token"
FAKE
        cat >"${TEST_ROOT}/bin/open" <<'FAKE'
#!/usr/bin/env bash
echo "$1" >>"$TEST_ROOT/opened"
FAKE
        chmod +x "${TEST_ROOT}/bin/okta-aws-cli" "${TEST_ROOT}/bin/open"
        export PATH="${TEST_ROOT}/bin:${PATH}"
    }

    cleanup() {
        if [ -n "${TEST_ROOT:-}" ] && [ -d "${TEST_ROOT}" ]; then
            rm -rf "${TEST_ROOT}"
        fi
    }
    Before 'setup'
    After 'cleanup'

    missing_gnu_tools() {
        ! command -v flock >/dev/null || ! date -d @0 >/dev/null 2>&1 || ! stat -c %Y / >/dev/null 2>&1
    }

    wrapper() {
        bash -o errexit -o nounset -o pipefail "$WRAPPER" "$@"
    }

    login() {
        wrapper web --org-domain example.okta.com --aws-acct-fed-app-id 0oaSPEC \
            --aws-iam-role arn:aws:iam::1:role/r --format process-credentials --open-browser
    }

    Describe 'when Okta refuses the first token'
        Skip if 'flock, GNU date and GNU stat are not on PATH' missing_gnu_tools

        It 'retries once with the AWS app tile opened after the device page'
            export FAKE_ACCEPT_ON=2
            When call login
            The status should be success
            The output should include '"AccessKeyId": "AKIDSPEC"'
            The error should include 'Sign in on the AWS app tab first'
            The contents of file "${TEST_ROOT}/args.2" should include '--open-step-up https://example.okta.com/home/amazon_aws/0oaSPEC/272'
        End

        It 'stops after a second refusal'
            export FAKE_ACCEPT_ON=3
            When call login
            The status should be failure
            The error should include 'https://example.okta.com/home/amazon_aws/0oaSPEC/272'
            The contents of file "${TEST_ROOT}/runs" should equal 2
        End
    End

    It 'opens the device page before the tile so the tile has focus'
        When call wrapper --open-step-up https://tile.example https://activate.example
        The status should be success
        The contents of file "${TEST_ROOT}/opened" should equal "https://activate.example
https://tile.example"
    End
End
