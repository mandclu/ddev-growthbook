#!/usr/bin/env bats

# Automated tests for ddev-growthbook.
#
# Run locally (skipping the GitHub release test):
#   bats tests/test.bats --filter-tags '!release'

setup() {
  set -eu -o pipefail

  export GITHUB_REPO="mandclu/ddev-growthbook"
  export PROJNAME="test-growthbook"
  export TESTDIR="${HOME}/tmp/bats-ddev/${PROJNAME}"
  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." && pwd)"

  mkdir -p "${TESTDIR}"
  cd "${TESTDIR}"
  ddev config --project-type=php --project-name="${PROJNAME}"
  ddev start -y
}

teardown() {
  cd "${TESTDIR}" || true
  ddev delete -Oy || true
  rm -rf "${TESTDIR}"
}

assert_services_healthy() {
  for svc in growthbook mongo growthbook-warehouse; do
    local container="ddev-${PROJNAME}-${svc}"
    run docker inspect -f '{{.State.Running}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "${container}"
    [ "$status" -eq 0 ]
    [[ "$output" == "true healthy" ]]
  done
}

assert_growthbook_endpoints() {
  # Internal API reachable from web container
  run ddev exec "curl -sf -o /dev/null -w '%{http_code}' http://growthbook:3100/healthcheck"
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]

  # External API & UI via DDEV Traefik router
  run curl -sfk -o /dev/null -w '%{http_code}' "https://${PROJNAME}.ddev.site:3100/healthcheck"
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]

  run curl -sfk -o /dev/null -w '%{http_code}' "https://${PROJNAME}.ddev.site:3000/"
  [ "$status" -eq 0 ]
  [ "$output" = "200" ]

  # PostgreSQL warehouse readiness & reachability from web
  run docker exec "ddev-${PROJNAME}-growthbook-warehouse" pg_isready -U growthbook -d growthbook
  [ "$status" -eq 0 ]
  run ddev exec "timeout 5 bash -c '</dev/tcp/growthbook-warehouse/5432'"
  [ "$status" -eq 0 ]

  # MongoDB ping
  run docker exec "ddev-${PROJNAME}-mongo" mongosh -u root -p growthbook_dev_password --authenticationDatabase admin --quiet --eval "db.runCommand({ ping: 1 }).ok"
  [ "$status" -eq 0 ]
  [ "$output" = "1" ]
}

@test "install from directory, verify services, and remove cleanly" {
  set -eu -o pipefail
  echo "# ddev add-on get ${DIR} for project ${PROJNAME}" >&3

  run ddev add-on get "${DIR}"
  [ "$status" -eq 0 ]

  [ -f .ddev/docker-compose.growthbook.yaml ]
  [ -f .ddev/commands/host/growthbook ]
  [ -f .ddev/.env.growthbook ]

  # Verify random secrets were generated
  local jwt_1 enc_1
  jwt_1="$(grep '^JWT_SECRET=' .ddev/.env.growthbook | cut -d= -f2-)"
  enc_1="$(grep '^ENCRYPTION_KEY=' .ddev/.env.growthbook | cut -d= -f2-)"
  [ -n "${jwt_1}" ]
  [ -n "${enc_1}" ]
  [ "${jwt_1}" != "${enc_1}" ]

  # Re-installing should preserve existing secrets
  run ddev add-on get "${DIR}"
  [ "$status" -eq 0 ]
  [ "$(grep '^JWT_SECRET=' .ddev/.env.growthbook | cut -d= -f2-)" = "${jwt_1}" ]
  [ "$(grep '^ENCRYPTION_KEY=' .ddev/.env.growthbook | cut -d= -f2-)" = "${enc_1}" ]

  run ddev restart -y
  [ "$status" -eq 0 ]

  assert_services_healthy
  assert_growthbook_endpoints

  # Clean removal
  run ddev add-on remove growthbook
  [ "$status" -eq 0 ]
  [ ! -e .ddev/docker-compose.growthbook.yaml ]
  [ ! -e .ddev/commands/host/growthbook ]
  [ ! -e .ddev/.env.growthbook ]

  # Project remains healthy after removal
  run ddev restart -y
  [ "$status" -eq 0 ]
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail
  echo "# ddev add-on get ${GITHUB_REPO} for project ${PROJNAME}" >&3

  run ddev add-on get "${GITHUB_REPO}"
  [ "$status" -eq 0 ]

  run ddev restart -y
  [ "$status" -eq 0 ]

  assert_services_healthy
  assert_growthbook_endpoints
}
