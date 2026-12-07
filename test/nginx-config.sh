#!/bin/sh
set -eu

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/miner-nginx-config-$$"
container_id=''

cleanup() {
  if [ -n "$container_id" ]; then
    docker stop "$container_id" >/dev/null 2>&1 || true
    container_id=''
  fi
  rm -rf "$test_dir"
}

mkdir -p "$test_dir"
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

openssl req -x509 -nodes -days 1 -newkey rsa:2048 \
  -keyout "$test_dir/key.pem" -out "$test_dir/cert.pem" \
  -subj '/CN=localhost' >/dev/null 2>&1

export SECRET_V1=test-active-token
export SECRET_V2=test-next-token
export BACKEND_HOST=127.0.0.1
export BACKEND_PORT=18080
export BACKEND_HTTP_PORT=18080
export BACKEND_WS_PORT=18080
export DNS_RESOLVER=127.0.0.1
export SSL_CERT_PATH=/nginx-test/cert.pem
export SSL_KEY_PATH=/nginx-test/key.pem

assert_status() {
  expected="$1"
  label="$2"
  shift 2
  actual=$(curl --silent --show-error --insecure --max-time 5 \
    --output /dev/null --write-out '%{http_code}' "$@")
  if [ "$actual" != "$expected" ]; then
    printf '%s: expected HTTP %s, got HTTP %s\n' \
      "$label" "$expected" "$actual" >&2
    return 1
  fi
}

wait_for_nginx() {
  url="$1"
  attempts=0
  while [ "$attempts" -lt 30 ]; do
    actual=$(curl --silent --insecure --max-time 1 --output /dev/null \
      --write-out '%{http_code}' "$url" 2>/dev/null || true)
    if [ "$actual" = 401 ]; then
      return 0
    fi
    attempts=$((attempts + 1))
    sleep 1
  done
  printf 'nginx did not become ready at %s\n' "$url" >&2
  docker logs "$container_id" >&2 || true
  return 1
}

for chain in tao eth; do
  case "$chain" in
    tao)
      template="$repo_root/examples/nginx/miner-gateway.tao.conf.template"
      ;;
    eth)
      template="$repo_root/examples/nginx/miner-gateway.eth.conf.template"
      ;;
  esac

  for mode in dual single; do
    if [ "$mode" = dual ]; then
      SECRET_V2_LINE=$(printf '"Bearer %s" 1;' "$SECRET_V2")
    else
      SECRET_V2_LINE=
    fi
    export SECRET_V2_LINE

    if [ "$chain" = tao ]; then
      # shellcheck disable=SC2016
      envsubst '${SECRET_V1} ${SECRET_V2_LINE} ${BACKEND_HOST} ${BACKEND_PORT} ${SSL_CERT_PATH} ${SSL_KEY_PATH}' \
        < "$template" > "$test_dir/${chain}-${mode}.conf"
    else
      # shellcheck disable=SC2016
      envsubst '${SECRET_V1} ${SECRET_V2_LINE} ${BACKEND_HOST} ${BACKEND_HTTP_PORT} ${BACKEND_WS_PORT} ${DNS_RESOLVER} ${SSL_CERT_PATH} ${SSL_KEY_PATH}' \
        < "$template" > "$test_dir/${chain}-${mode}.conf"
    fi

    printf 'events {}\nhttp {\n include /nginx-test/%s-%s.conf;\n server { listen 127.0.0.1:18080; location / { return 200 "rpc ok"; } }\n}\n' \
      "$chain" "$mode" > "$test_dir/${chain}-${mode}-nginx.conf"

    # Official nginx 1.31.0-alpine, pinned by digest for config checks.
    docker run --rm --entrypoint nginx --volume "$test_dir:/nginx-test:ro" \
      nginx@sha256:2f07d83bf561b506400dc183b1b2003803e39efbd22451f848adaba14d28c7c7 \
      -t -c "/nginx-test/${chain}-${mode}-nginx.conf"

    container_id=$(docker run -d --rm --entrypoint nginx \
      --publish 127.0.0.1::443/tcp \
      --volume "$test_dir:/nginx-test:ro" \
      nginx@sha256:2f07d83bf561b506400dc183b1b2003803e39efbd22451f848adaba14d28c7c7 \
      -g 'daemon off;' -c "/nginx-test/${chain}-${mode}-nginx.conf")
    host_port=$(docker port "$container_id" 443/tcp | sed -n 's/.*://p')
    endpoint="https://127.0.0.1:$host_port/"
    wait_for_nginx "$endpoint"

    assert_status 401 'request without bearer authentication' "$endpoint"
    assert_status 200 'active bearer authentication' \
      --header "Authorization: Bearer $SECRET_V1" "$endpoint"
    if [ "$mode" = dual ]; then
      assert_status 200 'rotation bearer authentication' \
        --header "Authorization: Bearer $SECRET_V2" "$endpoint"
    else
      assert_status 401 'rotation bearer rejected outside rotation' \
        --header "Authorization: Bearer $SECRET_V2" "$endpoint"
    fi

    docker stop "$container_id" >/dev/null
    container_id=''
    printf '%s (%s): authentication checks passed\n' "$chain" "$mode"
  done
done
