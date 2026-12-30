# Running hashd on Kubernetes (Beta)

> **Beta.** This guide and the example files under [docs/kubernetes/](kubernetes/) are beta.

[docs/kubernetes/Dockerfile](kubernetes/Dockerfile) and [docs/kubernetes/hashd.yaml](kubernetes/hashd.yaml) are examples your team owns and maintains, not hashd release artifacts. The Dockerfile installs hashd from the published installer (`install.sh --without-start --without-service`) and runs the control plane (`temporald`, `hashd-server`, `hashd-web`, and the built-in runner) in one pod.

## What the node and image must provide

From [INSTALL.md](INSTALL.md#requirements):

- **Linux kernel 6.2+ with Landlock enabled (Landlock ABI 3+)** on the host node (a host kernel feature, not provided by the container image). On Linux, the built-in runner uses the Landlock stage fence by default and will not start without ABI 3+. Before deploying, check the node kernel version (`kubectl get nodes -o wide` or `uname -r`) and confirm `landlock` appears in `/sys/kernel/security/lsm` on the node (or inspect `fence` in `hashd runner show local` after startup).
- **Git 2.46 or newer** (the example uses `debian:trixie-slim`, which ships Git 2.47+).
- **AI coding agent CLI and Node.js 20+** where the built-in runner executes agent stages (the example installs `@anthropic-ai/claude-code`; swap it for your agent, or omit both if all work runs on remote runners). Add any build or test toolchains your projects need if the built-in runner runs them.
- **A non-root user** (UID/GID `1000` in the example; `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, all capabilities dropped, `RuntimeDefault` seccomp).
- **A writable persistent volume with at least 512 MiB free** (checked by `/readyz` and `hashd doctor --production`).
- **Browser validation** is disabled by default in the example via `--without-browser`. Clear `HASHD_BROWSER_FLAG` at build time only if your image adds Chromium's shared libraries and your build and pod environments allow unprivileged user namespaces for Chromium's sandbox ([INSTALL.md](INSTALL.md#browser)).

## Build the image

Pin a published release tag (`v0.11.7` or newer, which adds `--without-start`) so upgrades step one release at a time (`HASHD_VERSION` defaults to `v0.11.7` and fetches that release's `install.sh`):

```bash
docker build \
  --build-arg HASHD_VERSION=v0.12.0 \
  -t registry.example.com/hashd:v0.12.0 \
  docs/kubernetes
docker push registry.example.com/hashd:v0.12.0
```

Because the build runs `install.sh --without-start --without-service`, the server never starts during the build and no `secret.key`, `tls/ca.key`, or `tls/server.key` is created in any image layer. External tools (`gitleaks`, `delta`, `rg`, `temporal-server`, `temporal-sql-tool`, and the forge CLIs) stay in the image under `/home/hashd/.hashd/tools/bin` (`HASHD_TOOLS_DIR`). The build-time database under `/home/hashd/.hashd` is never used at runtime because `HASHD_OPS_ROOT` points to the mounted volume.

To include your own [connector packages](CONNECTORS.md#install-a-private-connector), copy their wheels and `connector-packages.sha256` into `/home/hashd/.hashd/config/` before the `RUN` that runs `install.sh`. The build reads the list there, not on the mounted volume.

## One replica and one volume

The StatefulSet sets `replicas: 1`. Keep it at `1`: hashd's pidfile supervisor manages one ops directory, SQLite allows a single writer, and `hashd start` registers the Temporal namespace and housekeeping schedule.

Mount the `ReadWriteOnce` volume at a parent directory (`/var/lib/hashd`) and set `HASHD_OPS_ROOT` to a subdirectory (`/var/lib/hashd/ops`). The built-in runner stores its data in the sibling directory `<ops>-runner` (`/var/lib/hashd/ops-runner`). Mounting the volume directly at `HASHD_OPS_ROOT` puts `<ops>-runner` outside the volume, causing the built-in runner to fail to start or lose its storage on pod replacement.

What persists on `/var/lib/hashd`:

- SQLite databases (system `hashd.db` and per-project databases) and Temporal stores under `/var/lib/hashd/ops`
- Configuration (`/var/lib/hashd/ops/config.yaml`) and any installed license (`/var/lib/hashd/ops/license.jwt`)
- The certificate authority and TLS certificates (`/var/lib/hashd/ops/tls/`)
- Completed runtime upgrade steps (`/var/lib/hashd/ops/migrations`)
- The built-in runner's clones, checkouts, and workspace state (`/var/lib/hashd/ops-runner`)

What does **not** persist:

- Home-directory state (`/home/hashd`: agent CLI logins, client connection config and tokens under `~/.config/hashd`). It is lost whenever the pod is replaced. Register agent credentials in the server's encrypted store (`hashd agents login <agent> --push`, or shared project/team API keys) so they live on the volume ([REMOTE.md](REMOTE.md#invite-someone-to-a-team-server)).

## Store key Secret

hashd seals stored credentials and secrets with a 32-byte key from `HASHD_SECRET_KEY` (see [REMOTE.md](REMOTE.md#production-baseline)). Create the Kubernetes Secret referenced by `docs/kubernetes/hashd.yaml` before deploying:

```bash
kubectl create secret generic hashd-secret \
  --from-literal=secret-key="$(openssl rand -base64 32)"
```

Keep this Secret safe and back it up separately from hashd backups: when the store key comes from `HASHD_SECRET_KEY`, `hashd backup create` does not include it ([BACKUP.md](BACKUP.md#the-store-key)).

## Health probes

`hashd-server` serves exclusively over HTTPS with HTTP/2, and probes verify the server certificate against hashd's persisted CA (`$HASHD_OPS_ROOT/tls/ca.crt`). The example manifest uses `exec` probes:

- `startupProbe` and `livenessProbe`: `curl -fsS --http2 --cacert "$HASHD_OPS_ROOT/tls/ca.crt" -o /dev/null https://127.0.0.1:1337/livez`
- `readinessProbe`: `curl -fsS --http2 --cacert "$HASHD_OPS_ROOT/tls/ca.crt" -o /dev/null https://127.0.0.1:1337/readyz`

Do not replace them with Kubernetes `httpGet` probes: `httpGet` speaks HTTP/1.1 (which `hashd-server` refuses) and skips TLS verification. `startupProbe` allows up to ~3 minutes for a first start or upgrade migration before liveness checks begin. See [ARCHITECTURE.md](ARCHITECTURE.md#health-and-readiness-probes) for the probe contract.

## First owner (team mode)

`hashd-server` reads `deployment_mode` from `$HASHD_OPS_ROOT/config.yaml` at startup:

- In **team mode** (`deployment_mode: team`), startup refuses with `identity.unconfigured` if no active user exists yet.
- In **solo mode** (the default on an empty volume), startup auto-provisions an implicit `hashd@hashd-0` owner that cannot be removed and occupies a license seat.

To start directly in team mode with a real owner account (no implicit `hashd@hashd-0` owner):

1. Update the `image` in `docs/kubernetes/hashd.yaml` and create the `data-hashd-0` PVC (or apply the manifest, wait for `data-hashd-0` to bind, and scale to 0 before seeding; if solo mode already wrote an unused `$HASHD_OPS_ROOT/hashd.db*`, remove those files while scaled to 0):

   ```bash
   kubectl apply -f docs/kubernetes/hashd.yaml
   kubectl wait --for=create pvc/data-hashd-0 --timeout=60s
   kubectl wait --for=jsonpath='{.status.phase}'=Bound pvc/data-hashd-0 --timeout=60s
   kubectl scale statefulset/hashd --replicas=0
   kubectl wait --for=delete pod/hashd-0 --timeout=60s
   ```

2. Seed the owner user, obtain an owner token while the server is stopped, and enable team mode on the volume with a one-shot pod using your image. Save the printed access token as `OWNER_TOKEN` in your local shell for step 4:

   ```bash
   kubectl run hashd-bootstrap --rm -i --restart=Never \
     --image=registry.example.com/hashd:v0.12.0 \
     --overrides='{
       "spec": {
         "securityContext": {
           "runAsUser": 1000,
           "runAsGroup": 1000,
           "fsGroup": 1000,
           "runAsNonRoot": true,
           "seccompProfile": {"type": "RuntimeDefault"}
         },
         "containers": [{
           "name": "hashd-bootstrap",
           "image": "registry.example.com/hashd:v0.12.0",
           "command": ["sh", "-eu", "-c", "mkdir -p \"$HASHD_OPS_ROOT\" && rm -f \"$HASHD_OPS_ROOT\"/hashd.db* && hashd admin user add owner@example.com --name \"Team Owner\" && hashd admin user token owner@example.com && printf \"deployment_mode: team\\n\" > \"$HASHD_OPS_ROOT/config.yaml\""],
           "env": [{"name": "HASHD_OPS_ROOT", "value": "/var/lib/hashd/ops"}],
           "securityContext": {"allowPrivilegeEscalation": false, "capabilities": {"drop": ["ALL"]}},
           "volumeMounts": [{"name": "data", "mountPath": "/var/lib/hashd"}]
         }],
         "volumes": [{"name": "data", "persistentVolumeClaim": {"claimName": "data-hashd-0"}}]
       }
     }'
   ```

3. Scale the StatefulSet back to `1` and wait for `hashd-0` to become Ready. On startup, the container runs `hashd internal migrate-dbs` (writing the schema checkpoint) and execs `hashd start --foreground`, which starts `hashd-server` in team mode with Network access enabled by default:

   ```bash
   kubectl scale statefulset/hashd --replicas=1
   kubectl wait --for=create pod/hashd-0 --timeout=60s
   kubectl wait --for=condition=Ready pod/hashd-0 --timeout=180s
   ```

4. Issue a one-time setup key for the owner, set their password, and sign in from inside the pod:

   ```bash
   kubectl exec hashd-0 -- env HASHD_TOKEN="$OWNER_TOKEN" hashd admin user reset-key owner@example.com

   # Interactive (prompts for the setup key and new password):
   kubectl exec -it hashd-0 -- hashd set-password

   # Or non-interactive:
   printf '%s' "$OWNER_PASSWORD" | kubectl exec -i hashd-0 -- hashd set-password --key "$SETUP_KEY"

   # Sign in so subsequent CLI commands inside the pod carry a bearer token:
   kubectl exec -it hashd-0 -- hashd login owner@example.com
   ```

If you ever change `deployment_mode` on a running server (`hashd config set deployment_mode team`), the setting takes effect only after restarting the pod (`kubectl rollout restart statefulset/hashd`).

To invite teammates, see [REMOTE.md](REMOTE.md#invite-someone-to-a-team-server). To enable Microsoft Entra company sign-in (and optionally restrict passwords to the owner with `sso.login.password owner_only`), see [INSTALL.md](INSTALL.md).

## Network access, Public URL, and HTTP/2

The example manifest exposes `hashd-server` on cluster-internal Service `hashd:1337` and ships no controller-specific Ingress or Gateway.

Whatever sits in front of that Service (an Ingress controller, Gateway, or cloud load balancer) **must reach port 1337 over TLS with HTTP/2**. `hashd-server` refuses HTTP/1.1 requests with `505 server.http2_required`. Keep idle timeouts above 30 seconds and do not buffer streaming responses.

Configure the load balancer and set the Public URL (`hashd network url https://<host>`) following [REMOTE.md](REMOTE.md#public-url-and-load-balancers). In team mode, Network access is enabled by default so `hashd-server` listens on all interfaces and serves `/ui` through its authenticated HTTPS relay.

## Check the deployment

Once signed in inside the pod (`hashd login owner@example.com`), verify the production baseline:

```bash
kubectl exec hashd-0 -- hashd doctor --production
```

`hashd doctor --production` checks team mode, non-root execution, store-key custody (`HASHD_SECRET_KEY`), ops volume writability and free space, and fails with the underlying cause if the built-in runner did not start. Inspect the built-in runner directly with:

```bash
kubectl exec hashd-0 -- hashd runner list
kubectl exec hashd-0 -- hashd runner show local
```

A built-in runner that failed to start appears as `not started` with its cause.

The example Dockerfile streams `$XDG_RUNTIME_DIR/hashd/hashd-server.log`, `hashd-web.log`, and `temporald.log` to container stdout so `kubectl logs hashd-0` captures daemon output and errors across pod replacements.

## Upgrading

The container entrypoint runs `hashd internal migrate-dbs` before `exec hashd start --foreground`, so replacing the pod on the same volume migrates existing databases and runs pending runtime migrations into `/var/lib/hashd/ops/migrations`.

1. **Build and push the next release image** while the pod is still serving normally, without skipping a release (see [REMOTE.md](REMOTE.md#replace-the-server-from-a-new-image)):

   ```bash
   docker build --build-arg HASHD_VERSION=v<next> -t registry.example.com/hashd:v<next> docs/kubernetes
   docker push registry.example.com/hashd:v<next>
   ```

2. **Let running work stop or pause active workstreams.** Check active work (`hashd runner show local` and any remote runners) and let running stages finish, or pause workstreams with `hashd workstream pause <workstream>` and keep them paused until the new pod is Ready.
3. **Back up and copy the archive off the pod** before stopping the server:

   ```bash
   kubectl exec hashd-0 -- hashd backup create
   kubectl cp hashd-0:/var/lib/hashd/ops/backups/<archive>.tar.gz ./<archive>.tar.gz
   ```

   Remember that the backup does not hold `HASHD_SECRET_KEY`; keep your `hashd-secret` Secret.
4. **Stop hashd cleanly, then scale the StatefulSet down to `0`.** `hashd backup create` releases its restart hold before returning, so waiting workflows can resume during `kubectl cp`. Run `hashd stop --yes` first so hashd puts a restart hold in force and waits for every workflow to reach a safe stopping point before stopping the stack (stopping the foreground process exits the container, so scale to `0` immediately afterward):

   ```bash
   kubectl exec hashd-0 -- hashd stop --yes
   kubectl scale statefulset/hashd --replicas=0
   kubectl wait --for=delete pod/hashd-0 --timeout=60s
   ```

5. **Update the image and scale back to `1` on the same volume:**

   ```bash
   kubectl set image statefulset/hashd hashd=registry.example.com/hashd:v<next>
   kubectl scale statefulset/hashd --replicas=1
   kubectl wait --for=create pod/hashd-0 --timeout=60s
   kubectl wait --for=condition=Ready pod/hashd-0 --timeout=180s
   ```

6. **Upgrade remote runners** to the same release ([REMOTE.md](REMOTE.md#upgrade-a-server-and-its-runners)).

## Projects whose tests need Docker

Do not run Docker-in-Docker on the server pod's built-in runner. Connect a remote runner on a host that has Docker ([ADD_RUNNER.md](ADD_RUNNER.md)) and place those projects on that runner.
