# Verifiable Task Execution

A small example for [HashBox Preview](https://github.com/jandigitrust/hashbox): build its Azure confidential VM, then run GA4GH Service Info and Funnel as OCI application containers. HashBox owns the Guix image, Azure deployment, Secure Boot checks, and built-in Attestor. This repository supplies only the two application configurations and Funnel's Dockerfile.

Funnel uses the guest Docker socket to execute TES tasks; submit only trusted tasks. The application pair passed a local guest-style launch and one TES task. The updated Guix image and Azure boot/reboot have not yet been checked end to end.

## 1. Build HashBox

Follow the [HashBox setup guide](https://github.com/jandigitrust/hashbox#readme) for prerequisites, `az login`, an active subscription, an owner-only profile and SSH key. HashBox checks region quota and cost before creating billable resources. Funnel requires the Docker runtime profile currently proposed in [HashBox PR #2](https://github.com/jandigitrust/hashbox/pull/2). Until it is merged, use that PR:

```sh
git clone https://github.com/jandigitrust/hashbox.git ../hashbox
cd ../hashbox
git fetch origin pull/2/head
git checkout FETCH_HEAD
./bin/setup-venv
# Complete the profile setup in the HashBox README.
.venv/bin/hashbox regions --profile dev
.venv/bin/hashbox run --profile dev --region REGION
cd -
```

Keep the run ID and CVM address from HashBox. Its Azure builder performs the Guix/VHD build remotely. Use `hashbox status RUN_ID` to inspect the run and `hashbox cleanup RUN_ID` when finished.

## 2. Build the application images

On a Docker host with Buildx, from this repository root:

```sh
mkdir -p .local
git clone https://github.com/ga4gh/ga4gh-service-info-sidecar.git .local/service-info
git -C .local/service-info checkout 9f4236bacc04df5dfa3a5a5cd823b3bc0042db05
git clone https://github.com/calypr/funnel.git .local/funnel
git -C .local/funnel checkout 056635477fbc4560bdd084313126f8db37727010

docker buildx build --platform linux/amd64 --load -t vte-service-info:9f4236b .local/service-info
docker buildx build --platform linux/amd64 --load -f Dockerfile.funnel -t vte-funnel:0566354 .local/funnel
docker save -o .local/apps.tar vte-service-info:9f4236b vte-funnel:0566354
shasum -a 256 .local/apps.tar
```

`Dockerfile.funnel` adds a Docker CLI to Funnel so its local TES worker can use the guest Docker daemon. Record the archive digest before transfer.

## 3. Deliver and start on the CVM

Use the CVM address, SSH private key and pinned `known_hosts` recorded by HashBox. Replace these placeholders; keep host-key checking enabled:

```sh
CVM_IP=YOUR_CVM_ADDRESS
SSH_KEY=YOUR_PRIVATE_KEY_PATH
KNOWN_HOSTS=YOUR_HASHBOX_KNOWN_HOSTS_PATH
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN_HOSTS" hashbox@"$CVM_IP" 'mkdir -p ~/vte'
scp -i "$SSH_KEY" -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN_HOSTS" .local/apps.tar service-info.yaml funnel.yaml hashbox@"$CVM_IP":~/vte/
ssh -i "$SSH_KEY" -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN_HOSTS" hashbox@"$CVM_IP"
```

In the CVM, compare `sha256sum apps.tar` with the recorded digest, then run:

```sh
cd ~/vte
sha256sum apps.tar
sudo install -d -m 0700 -o "$(id -u)" -g "$(id -g)" /var/lib/vte
sudo install -d -m 0700 -o "$(id -u)" -g "$(id -g)" /var/lib/vte/work
docker load -i apps.tar

docker run -d --name vte-service-info --restart unless-stopped \
  --network host --read-only --cap-drop ALL --security-opt no-new-privileges \
  -e PORT=18081 -e SERVICE_CONFIG_PATH=/etc/vte/service-info.yaml \
  -v "$PWD/service-info.yaml:/etc/vte/service-info.yaml:ro" \
  vte-service-info:9f4236b

docker run -d --name vte-funnel --restart unless-stopped \
  --network host --workdir /var/lib/vte \
  -e FUNNEL_CONFIG=/etc/vte/funnel.yaml \
  -e DOCKER_HOST=unix:///var/run/docker.sock \
  -v /var/lib/vte:/var/lib/vte \
  -v "$PWD/funnel.yaml:/etc/vte/funnel.yaml:ro" \
  -v /var/run/docker.sock:/var/run/docker.sock \
  vte-funnel:0566354 server run

curl --fail http://127.0.0.1:18081/service-info
curl --fail http://127.0.0.1:18082/v1/service-info
```

The services remain on guest loopback. For remote access, use an SSH tunnel with HashBox's pinned host key. These HTTP checks establish service startup, not an attestation verdict. Stop the two containers with `docker rm -f vte-service-info vte-funnel` and clean up Azure with HashBox's `cleanup RUN_ID` when finished.
