# credential_process front for okta-aws-cli:
#   credential_process = okta-aws-cached web --org-domain ... --format process-credentials --open-browser ...
#
# The AWS CLI and SDKs run credential_process on every call and never cache
# what it prints, so each call would open a new Okta activation page. This
# keeps one login per argument set until five minutes before it expires, and
# a lock makes parallel callers wait for that one login instead of each
# opening a page. okta-aws-cli hides its errors in process-credentials mode
# (an empty answer, exit 0), so the login runs in env-var mode, which reports
# them.
#
# An AWS app whose sign-on policy re-authenticates after a set time refuses a
# token whose browser session signed in earlier than that ("The application's
# assurance requirements are not met by the 'subject_token'"), and
# okta-aws-cli calls every such refusal a stale token. A device page alone
# never asks for a new sign-in, because the okta-aws-cli app's own policy is
# met. So on a refusal the login runs once more and opens the device page and
# then the AWS app's tile: signing in on the tile meets the app's policy, and
# the device page approved after it gets a token the app accepts. A second
# refusal stops the login. A failed login is printed and blocks new pages for
# two minutes, so a retry loop cannot flood the browser.
# OKTA_AWS_CACHED_FORCE=1 skips that.

if [[ "${1:-}" == --open-step-up ]]; then
  open "$3"
  open "$2"
  exit 0
fi

cache="${XDG_CACHE_HOME:-$HOME/.cache}/okta-aws"
umask 077
mkdir -p "$cache"
key=$(printf '%s\0' "$@" | sha256sum | cut -c1-32)
creds="$cache/$key.json"
failed="$cache/$key.failed"
margin=300
cooldown=120

fresh() {
  [[ -s "$creds" ]] && jq -e --argjson margin "$margin" '(.Expiration | fromdateiso8601) > (now + $margin)' "$creds" >/dev/null 2>&1
}

if fresh; then
  exec cat "$creds"
fi
exec 9>"$cache/$key.lock"
flock 9
if fresh; then
  exec cat "$creds"
fi

if [[ -z "${OKTA_AWS_CACHED_FORCE:-}" && -s "$failed" ]] && (($(date +%s) - $(stat -c %Y "$failed") < cooldown)); then
  echo "okta-aws-cached: the last Okta login failed less than ${cooldown}s ago, so no new page opens (OKTA_AWS_CACHED_FORCE=1 retries now):" >&2
  cat "$failed" >&2
  exit 1
fi

args=()
duration=3600
org=""
app=""
while (($# > 0)); do
  case "$1" in
  --format) shift ;;
  --format=*) ;;
  --org-domain)
    org=$2
    args+=("$1" "$2")
    shift
    ;;
  --aws-acct-fed-app-id)
    app=$2
    args+=("$1" "$2")
    shift
    ;;
  --aws-session-duration)
    duration=$2
    args+=("$1" "$2")
    shift
    ;;
  --aws-session-duration=*)
    duration=${1#*=}
    args+=("$1")
    ;;
  *) args+=("$1") ;;
  esac
  shift
done
args+=(--format env-var)

errors="$cache/$key.err"
answer="$cache/$key.out"

run_login() {
  started=$(date +%s)
  okta-aws-cli "$@" >"$answer" 2>"$errors" &
  login=$!
  tail -n +1 -f "$errors" >&2 &
  echoing=$!
  refused=""
  while kill -0 "$login" 2>/dev/null; do
    if grep -q 'appears to be stale' "$errors"; then
      refused=1
      kill "$login" 2>/dev/null || true
      break
    fi
    sleep 1
  done
  status=0
  wait "$login" || status=$?
  kill "$echoing" 2>/dev/null || true
  output=$(cat "$answer")
  rm -f "$answer"
}

run_login "${args[@]}"
tile=""
if [[ -n "$refused" && -n "$org" && -n "$app" ]]; then
  tile="https://$org/home/amazon_aws/$app/272"
  echo "okta-aws-cached: the AWS app wants a newer Okta sign-in than this browser session has. Sign in on the AWS app tab first, then approve the device page." >&2
  run_login "${args[@]}" --open-browser-command "$0 --open-step-up $tile"
fi

value() {
  sed -n "s/^export $1=//p" <<<"$output" | tr -d "\"'"
}

id=$(value AWS_ACCESS_KEY_ID)
secret=$(value AWS_SECRET_ACCESS_KEY)
token=$(value AWS_SESSION_TOKEN)
if [[ "$status" -ne 0 || -z "$id" || -z "$secret" || -z "$token" ]]; then
  {
    if [[ -n "$refused" && -n "$tile" ]]; then
      echo "Okta refused the token for the AWS app again after the sign-in on its tile ($tile)."
      echo "Sign in on that tile, then approve the next device page, or run okta-aws-cli with --debug-api-calls to read Okta's reason."
    elif [[ -n "$refused" ]]; then
      echo "Okta refused the token for the AWS app, and without --org-domain and --aws-acct-fed-app-id there is no tile to sign in on."
      echo "Sign in to the AWS app in the browser, then try again."
    else
      echo "okta-aws-cli exited $status without credentials:"
      grep -i -m 5 'error' "$errors" || tail -n 10 "$errors"
    fi
  } >"$failed"
  rm -f "$errors"
  cat "$failed" >&2
  exit 1
fi
rm -f "$errors" "$failed"

jq -n --arg id "$id" --arg secret "$secret" --arg token "$token" \
  --arg expiration "$(date -u -d "@$((started + duration))" +%Y-%m-%dT%H:%M:%SZ)" \
  '{Version: 1, AccessKeyId: $id, SecretAccessKey: $secret, SessionToken: $token, Expiration: $expiration}' >"$creds.tmp"
mv "$creds.tmp" "$creds"
cat "$creds"
