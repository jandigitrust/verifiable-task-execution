# Verifiable Task Execution

A launchpad for running [HashBox Preview](https://github.com/jandigitrust/hashbox)
with a GA4GH Service Info sidecar and Funnel's GA4GH Task Execution Service
(TES). The scripts pin their public source, build two application images,
prepare a separate HashBox checkout with a Guix Docker runtime profile,
deploy a Secure Boot Azure CVM, and submit one TES task inside that guest.

**Proof boundary:** the local Docker preflight and a guest-style launch of the
saved `linux/amd64` images in Docker Desktop's Linux host network have completed
one TES task successfully. The new Guix overlay and the end-to-end CVM
deployment path still need a fresh Azure build and guest run. A completed
HashBox boot check proves the CVM's Secure Boot and vTPM configuration; it is
not an attestation report and does
not by itself prove that a TES task ran confidentially.

## Components

| Component | Pinned source | Role |
| --- | --- | --- |
| HashBox Preview | [`jandigitrust/hashbox`](https://github.com/jandigitrust/hashbox), commit `47f7d7e1577640385e0d6b57375cd98c27b350fd` | Builds and verifies the Guix CVM. |
| Service Info sidecar | [`ga4gh/ga4gh-service-info-sidecar`](https://github.com/ga4gh/ga4gh-service-info-sidecar), commit `9f4236bacc04df5dfa3a5a5cd823b3bc0042db05` | Reports the TES identity. |
| Funnel | [`calypr/funnel`](https://github.com/calypr/funnel), commit `056635477fbc4560bdd084313126f8db37727010` | Accepts and executes TES tasks. |
| Task executor | Alpine 3.22 at the manifest digest in [`task.json`](task.json) | Prints one known line. |

The HashBox checkout, source clones, image archives, run records, and evidence
are under ignored, owner-only `.local/`. The original HashBox repository is not
modified. [`patches/hashbox-docker-runtime.patch`](patches/hashbox-docker-runtime.patch)
adds cgroup2, D-Bus, polkit, elogind, containerd and Docker services to the pinned
Guix checkout. It supplies a Docker runtime capability rather than Funnel
itself. Funnel is one use case: its local TES backend receives the Docker
socket to launch task containers. Service Info is supplied as another
application container at deployment. The guest `hashbox` account has Docker
group access, so run only trusted tasks in this demo. Kubernetes runtimes
need separate profiles and guest proof.

## Requirements

The operator needs Python 3.11+, Git, OpenSSH, `curl`, Docker with Buildx, and
enough disk for two image builds. Build the guest images on a `linux/amd64`
Docker host or a Buildx context that supports that platform. Install the
[Azure CLI](https://learn.microsoft.com/en-us/cli/azure/install-azure-cli/)
and [OpenTofu](https://opentofu.org/docs/intro/install/), run `az login`, and
select an active Azure subscription. The
[HashBox requirements](https://github.com/jandigitrust/hashbox#requirements)
list the needed resource permissions, registered providers and SSH access.
The Guix image and signed VHD are built on HashBox's Azure builder, not on the
operator machine.

**Azure resources are billable.** HashBox shows VM prices and checks quota
before creation. Its builder is retained deallocated by default; its disk and
public IP, the Gallery version, and the running CVM remain billable until
cleanup. App image builds use the selected Docker host's resources.

## Build and deploy in a HashBox CVM

1. Prepare the pinned HashBox checkout and its CLI:

   ```sh
   ./bin/prepare-hashbox
   ```

2. Create an SSH key and owner-only Azure profile. These commands preserve
   existing files:

   ```sh
   umask 077
   mkdir -p "$HOME/.ssh" .local/hashbox/.local/profiles
   chmod 700 "$HOME/.ssh" .local/hashbox/.local/profiles
   if [ ! -e "$HOME/.ssh/hashbox-demo" ] && [ ! -e "$HOME/.ssh/hashbox-demo.pub" ]; then
     ssh-keygen -t ed25519 -N '' -f "$HOME/.ssh/hashbox-demo"
   fi
   if [ ! -e .local/hashbox/.local/profiles/dev.toml ]; then
     cp .local/hashbox/examples/dev.toml .local/hashbox/.local/profiles/dev.toml
   fi
   chmod 600 .local/hashbox/.local/profiles/dev.toml
   az account show --query '{name:name,id:id,state:state}' --output table
   ```

   Edit `dev.toml` to select that enabled subscription, set
   `access.ssh_public_key` to the absolute path of the `.pub` file, and set
   `access.ssh_source` to your public IPv4 `/32`. The profile also selects the
   builder and CVM VM sizes. HashBox uses this explicit subscription even if
   Azure CLI's default differs. The [HashBox profile guide](https://github.com/jandigitrust/hashbox#select-the-azure-subscription-and-profile)
   describes every field. An existing owner-only profile can instead be
   selected with `HASHBOX_DEMO_PROFILE_FILE=/absolute/path/dev.toml`; its
   `name` must match `--profile`. Keep the private SSH key outside this
   repository. If only one file of an existing key pair is present, choose a
   different key basename and update `access.ssh_public_key`.

3. Choose a region with quota, then build the two `linux/amd64` application
   archives and launch the full deployment:

   ```sh
   ./bin/hashbox regions --profile dev
   ./bin/build-guest
   ./bin/deploy --profile dev --region REGION
   ```

`bin/deploy` calls HashBox `run`, which builds the Guix VHD on Azure, signs it,
publishes an exact Gallery version in the selected region, and checks the
CVM's Secure Boot, UEFI db, vTPM and Azure properties. It then checks the
run's ownership and power state, repeats the Azure and guest boot readback,
uses HashBox's pinned SSH host key, uploads the exact image archives and guest
configuration, verifies every transferred SHA-256, launches Service Info and
Funnel through Docker, and submits [`task.json`](task.json) to Funnel from
inside the guest. The guest result and image identities are saved under
`.local/deployments/RUN_ID*`. The script stops on a failed check and preserves
the Azure run and local evidence for inspection. It does not turn a failed
task into a successful deployment.

For an already completed CVM built with this overlay, use
`./bin/deploy --profile dev --run-id RUN_ID` to deploy the application without
rebuilding HashBox. The script rejects an unowned or stopped CVM and a guest
without the expected Docker socket. It never adopts a random VM.
If a long builder run loses its SSH connection, use
`./bin/hashbox resume RUN_ID` first; once it completes, use the same
`--run-id` deployment command. The run ID appears in the deployment log under
`.local/deployments/` and in HashBox's owner-only run record.

After inspecting the evidence, remove this run's owned Azure groups with
`./bin/hashbox cleanup RUN_ID`. See HashBox's README for its retained-builder
and borrowed-builder cleanup rules. The application uses guest host networking;
Azure ingress must remain limited to the SSH rule that HashBox creates. Access
the TES API through a pinned SSH tunnel rather than opening another NSG port.

## Local application preflight

The optional local path checks the application pairing before an Azure run.
It is designed for macOS on Apple Silicon with Docker Desktop; it builds
`linux/arm64` images and uses the local Docker socket. It does not exercise
HashBox or produce a CVM claim.

```sh
./bin/build
./bin/up
./bin/check
./bin/down
```

The two endpoints listen on `127.0.0.1:18081/service-info` and
`127.0.0.1:18082/v1/service-info`. `check` confirms matching TES identities,
waits for one `COMPLETE` task, verifies the printed line, and writes a response
record to `.local/evidence/`. `down` removes only this Compose project. Local
images and evidence remain until you remove them. The local Funnel container
has broad access to the operator's Docker daemon; use it only on a trusted
machine.

## Verification still required

The new HashBox overlay has passed patch application, Python and shell parse,
and source archive collection checks. Both saved guest images were also loaded
and exercised locally: their exact launcher started both services and Funnel
completed one TES task. This has not yet passed a Guix image build or an Azure
guest run. A fresh run must confirm that Docker starts in the CVM, both
application images run there, Funnel executes the task there, and HashBox's
Secure Boot and TPM proof still passes. An Attestor/Confido verdict for this
TES task and independent reference values
remain separate work; this repository claims no such attestation.

## License

The launchpad code and configuration are licensed under
[`GPL-2.0-or-later`](LICENSE). The pinned upstream projects retain their own
licenses; this repository fetches them into ignored local checkouts.
