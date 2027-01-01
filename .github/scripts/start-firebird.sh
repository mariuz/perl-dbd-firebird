#!/bin/bash
# Start a Firebird server in the docker container "firebird" and wait for it:
# SYSDBA / masterkey, ports 3050 and 3051 (events), and /firebird/data shared
# with the host, where the test database is created.
#
# usage: start-firebird.sh <tag of the firebirdsql/firebird image, e.g. 5>
set -e

sudo mkdir -p /firebird/data
sudo chmod 777 /firebird/data

IMAGE=firebirdsql/firebird:${1:?tag of the image}
for i in 1 2 3; do
  docker pull $IMAGE && break
  [ "$i" -eq 3 ] && { echo "ERROR: failed to pull $IMAGE"; exit 1; }
  echo "docker pull failed (attempt $i/3), retrying in 10 seconds..."
  sleep 10
done

# RemoteAuxPort is pinned and published so that the event tests work
docker run -d \
  --name firebird \
  -e FIREBIRD_ROOT_PASSWORD="masterkey" \
  -e FIREBIRD_CONF_WireCrypt="Enabled" \
  -e FIREBIRD_CONF_AuthServer="Legacy_Auth;Srp;Win_Sspi" \
  -e FIREBIRD_CONF_RemoteAuxPort="3051" \
  -p 3050:3050 -p 3051:3051 \
  -v /firebird/data:/firebird/data \
  $IMAGE

echo "Waiting for Firebird to start..."
for i in $(seq 1 30); do
  if docker exec firebird /opt/firebird/bin/isql -user SYSDBA -password masterkey -z 2>&1 | grep -q "ISQL Version"; then
    echo "Firebird is ready!"
    break
  fi
  [ "$i" -eq 30 ] && { echo "ERROR: Firebird did not start"; docker logs firebird; exit 1; }
  sleep 2
done
docker ps -a
