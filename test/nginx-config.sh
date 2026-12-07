#!/bin/sh
set -eu

repo_root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
test_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/miner-nginx-config-$$"
mkdir -p "$test_dir"

openssl req -x509 -nodes -days 1 -newkey rsa:2048 \
  -keyout "$test_dir/key.pem" -out "$test_dir/cert.pem" \
  -subj '/CN=localhost' >/dev/null 2>&1

export SECRET_V1=test-secret
export SECRET_V2_LINE='"Bearer next-secret" 1;'
export BACKEND_HOST=127.0.0.1
export BACKEND_PORT=9944
export BACKEND_HTTP_PORT=8545
export BACKEND_WS_PORT=8546
export DNS_RESOLVER=127.0.0.1
export SSL_CERT_PATH=/nginx-test/cert.pem
export SSL_KEY_PATH=/nginx-test/key.pem

# shellcheck disable=SC2016
envsubst '${SECRET_V1} ${SECRET_V2_LINE} ${BACKEND_HOST} ${BACKEND_PORT} ${SSL_CERT_PATH} ${SSL_KEY_PATH}' \
  < "$repo_root/examples/nginx/miner-gateway.tao.conf.template" \
  > "$test_dir/tao.conf"
# shellcheck disable=SC2016
envsubst '${SECRET_V1} ${SECRET_V2_LINE} ${BACKEND_HOST} ${BACKEND_HTTP_PORT} ${BACKEND_WS_PORT} ${DNS_RESOLVER} ${SSL_CERT_PATH} ${SSL_KEY_PATH}' \
  < "$repo_root/examples/nginx/miner-gateway.eth.conf.template" \
  > "$test_dir/eth.conf"

for chain in tao eth; do
  printf 'events {}\nhttp { include /nginx-test/%s.conf; }\n' "$chain" \
    > "$test_dir/${chain}-nginx.conf"
  # Official nginx 1.31.0-alpine, pinned by digest and used only for syntax checks.
  docker run --rm --entrypoint nginx --volume "$test_dir:/nginx-test:ro" \
    nginx@sha256:2f07d83bf561b506400dc183b1b2003803e39efbd22451f848adaba14d28c7c7 \
    -t -c "/nginx-test/${chain}-nginx.conf"
done
