# gcp-fleet-telemetry-lab

A robot fleet telemetry pipeline on Google Cloud, built and then deliberately broken to practise the reliability side of event-driven systems: least-privilege identity, guaranteed delivery, backlog alerting, incident response and data recovery.

Simulated delivery robots publish heartbeats (robot ID, battery, status) to **Pub/Sub**. Pub/Sub pushes each message, signed with an OIDC token, to a **private Cloud Run** service that writes it to **Cloud SQL for PostgreSQL**. Messages that cannot be delivered after five attempts go to a **dead-letter topic** instead of being lost, and a **Cloud Monitoring** alert fires when deliveries stall.

```
robot simulator ──► Pub/Sub topic ──(push + OIDC token)──► Cloud Run (private) ──► Cloud SQL (Postgres)
(robot-publisher SA)      │             (pubsub-invoker SA)   (telemetry-run SA)        ▲
                          │                                                             │ Cloud SQL connector
                          └── dead-letter topic (after 5 failed deliveries) ──► replay ──┘ (IAM auth, no IP allowlist)
```

## Results at a glance

| | |
|---|---|
| Normal operation | 20 heartbeats from 5 robots, all stored ([screenshot](docs/screenshots/04-telemetry-rows.png)) |
| Incident drill | IAM permission removed; 20 heartbeats undeliverable for 22 minutes |
| Detection | Backlog alert fired about 5½ minutes after the first failed delivery |
| Recovery | All 20 dead-lettered heartbeats replayed; **no data lost** (20 → 40 rows) |

## What it demonstrates

| Area | How |
|---|---|
| **IAM, least privilege** | Three service accounts, one per job: `robot-publisher` can only publish to one topic, `pubsub-invoker` can only invoke one service, `telemetry-run` can only connect to Cloud SQL and read one secret. Bindings sit on the individual resource wherever possible, not the project. The default compute service account is not used. |
| **Private service** | Cloud Run requires IAM authentication: anonymous requests get **403**, a verified identity gets **200**. |
| **Secrets** | The database password lives in Secret Manager and is injected at deploy time; it never appears in code or config. |
| **Database access** | Cloud SQL Python Connector authenticates with the service account's IAM identity over an encrypted tunnel; no IP allowlisting, firewall rules or certificates. |
| **Delivery guarantees** | Push subscription with exponential backoff (10–60s) and a dead-letter topic after 5 attempts. |
| **Zero-downtime updates** | A code fix shipped as revision `00002`; Cloud Run moved 100% of traffic to it and kept `00001` available. |
| **Alerting** | Cloud Monitoring alert on *oldest unacked message age* > 60s, with an email channel, open and close notifications, and a runbook embedded in the alert. Exported as code in [`monitoring/alert-policy.json`](monitoring/alert-policy.json). |
| **Incident response** | Scripted break/fix drill with a safe dead-letter replay that never acknowledges a message before it is republished. |

## Build walkthrough

### 1. Private Cloud Run service

Deployed from source (Cloud Build buildpacks → Artifact Registry → Cloud Run) running as `telemetry-run`, with `--no-allow-unauthenticated`.

![Unauthenticated request gets 403, authenticated gets 200](docs/screenshots/01-curl-auth.png)

![Revision 00002 serving 100% of traffic](docs/screenshots/02a-cloud-run-revisions.png)

![Require authentication (IAM) and the dedicated runtime service account](docs/screenshots/02b-cloud-run-security.png)

### 2. Pub/Sub push subscription with dead lettering

![Push endpoint, OIDC service account, exponential backoff, dead-letter topic with 5 attempts](docs/screenshots/03-pubsub-subscription.png)

The Pub/Sub service agent also needs `roles/pubsub.publisher` on the dead-letter topic and `roles/pubsub.subscriber` on the source subscription. Without them, dead lettering is silently not applied.

### 3. End-to-end check

20 heartbeats from 5 robots, then the latest reading per robot using `DISTINCT ON`:

![20 rows stored; latest reading per robot](docs/screenshots/04-telemetry-rows.png)

### 4. Backlog alert

*Oldest unacked message age* is the equivalent of SQS's `ApproximateAgeOfOldestMessage`. It rises for any delivery failure (auth, crash, slowness, database), so it catches causes nobody predicted.

- Rolling window **1 min**, function **max** (a stuck message must not be averaged away)
- Threshold **> 60s**, retest window **1 min**
- Email on open **and** close; runbook text included in the notification

![Alert policy review](docs/screenshots/05a-alert-policy.png)

## Incident drill

**Scenario:** someone "cleans up" IAM and removes `roles/run.invoker` from `pubsub-invoker` on the Cloud Run service. Every component still looks healthy on its own; only the connection between them is broken.

### Timeline (Toronto time, 7 Dec 2026)

| Time | Event |
|---|---|
| 3:32 pm | Invoker binding removed |
| ~3:37 pm | Robots publish; every push delivery is rejected with **403** |
| 3:37–3:39 | Backlog age climbs in steps (60s → 75s → ~85s) as retries back off |
| ~3:40 | Backlog drops to 0: messages reached 5 attempts and moved to the dead-letter topic |
| **3:42:41** | **Alert opened** (*value 75s*), email received |
| 3:44:46 | Alert closed, **while the cause was still present** |
| 3:54 pm | Binding restored (outage window: 22 minutes) |
| 3:55–4:00 pm | 20 dead-lettered messages replayed; all reached the database |

### Evidence

The alert firing, with the step-shaped climb from the retries:

![Backlog crosses the 60s threshold; alert opened and closed](docs/screenshots/05b-alert-fired.png)

Cloud Run logs: `POST` requests from `APIs-Google` (Pub/Sub's push agent) rejected with 403. A 403 from a known Google caller points straight at IAM (authorization), not authentication.

![403 responses to Pub/Sub push requests](docs/screenshots/06a-cloud-run-403s.png)

Dead-lettered heartbeat, intact, with its 5 failed delivery attempts:

![Dead-lettered message with delivery count 5](docs/screenshots/06b-dead-letter-messages.png)

After the fix and replay: 20 rows from before the incident, 20 recovered after it.

![20 before, 20 recovered, 40 total](docs/screenshots/06c-recovery-count.png)

### Post-incident review

- **Detection:** the backlog alert, not error logs, gave the first signal, because the failure happened before the request reached application code. The 403s in the Cloud Run logs then identified the cause.
- **Detection delay (~5½ min):** Pub/Sub metrics arrive in Cloud Monitoring 2–4 minutes late, plus the 1-minute retest window. Acceptable for telemetry; a tighter target would need a metric with less delay, such as a log-based metric on 403s.
- **Blind spot found:** the alert **closed on its own** at 3:44 pm while the permission was still missing. The dead-letter topic removed the failed messages from the backlog, so the metric looked healthy even though nothing was being delivered. **Fix:** a second alert on the dead-letter subscription (*unacked messages > 0*).
- **Impact:** none permanent. Messages were held in the dead-letter topic and replayed.
- **Recovery design:** the replay pulls one message without acknowledging it, republishes it, and acknowledges only after the publish succeeds, so a failed replay leaves the message in place.
- **Prevention:** manage IAM bindings in Terraform with code review, so a permission cannot be removed outside a reviewed change.

## Things I ran into

- **`/healthz` returns Google's own 404 on Cloud Run.** Cloud Run reserves some URL paths ending in `z` and answers them before the request reaches the container. The endpoint was renamed to `/health`. A 404 that isn't your app's own page is a sign that something in front of the app answered.
- **The alert UI shows the threshold in milliseconds;** the metric itself is in seconds. 60 seconds had to be entered as `60000`, and the exported JSON stores `60`.
- **Cloud Run has two URLs per service** (a hash-style `*.a.run.app` and a project-number/region URL). Both route to the same service; `gcloud run services describe` returns the hash-style one, which the push subscription used.
- **Cloud Shell sessions reset** after inactivity, wiping shell variables and switching back to the default project. `env.sh` re-derives everything (including the Cloud Run URL) and is loaded from `~/.bashrc`.
- **`gcloud sql connect` now starts the Cloud SQL Auth Proxy** (encrypted, IAM-authenticated tunnel) instead of allowlisting the client IP.
- **Source deploys create the Artifact Registry repository automatically,** and the build may run in a different region from the service; only the image and service need to be in the target region.

## Repository layout

```
app/                          Cloud Run service (Flask + SQLAlchemy + Cloud SQL Python Connector)
monitoring/alert-policy.json  Backlog alert as code (gcloud monitoring policies create --policy-from-file=...)
scripts/env.sh                Shared variables; re-derives the Cloud Run URL after a Cloud Shell restart
scripts/01-setup.sh           APIs, IAM, Cloud SQL, Secret Manager, Cloud Run, Pub/Sub
scripts/02-simulate-fleet.sh  Publishes heartbeats as the robot-publisher identity
scripts/03-break.sh           Incident drill: removes the invoker permission and sends traffic
scripts/04-fix.sh             Peeks at dead letters, restores the permission, replays
scripts/05-replay-dlq.sh      Safe dead-letter replay (republish first, acknowledge after)
scripts/99-teardown.sh        Deletes the lab resources
docs/screenshots/             Evidence from the run above
```

## Run it yourself

Run in Cloud Shell (it already has `gcloud`, `psql`, `jq` and `openssl`), in a new project with billing enabled.

```bash
git clone https://github.com/oludevops/gcp-fleet-telemetry-lab && cd gcp-fleet-telemetry-lab
gcloud config set project YOUR_PROJECT_ID
./scripts/01-setup.sh                 # ~10-15 min, mostly Cloud SQL creation
./scripts/02-simulate-fleet.sh 20 5   # 20 heartbeats from 5 robots

# Verify (01-setup.sh prints the password; or: gcloud secrets versions access latest --secret=db-pass)
gcloud sql connect fleet-db --user=fleet-app --database=fleet
#   SELECT count(*) FROM telemetry;

# Alert: create an email notification channel, then
gcloud monitoring policies create --policy-from-file=monitoring/alert-policy.json
#   and attach the channel to the policy in the console (Alerting > policy > Edit)

./scripts/03-break.sh                 # incident drill; wait for the alert
./scripts/04-fix.sh                   # restore and replay
./scripts/99-teardown.sh              # or delete the project
```

Approximate cost: a few cents per hour while Cloud SQL (`db-f1-micro`) is running; the other services stay within free tiers at this volume.

## Next steps

- Add the dead-letter queue alert identified in the post-incident review.
- Define SLIs/SLOs (delivery success rate, end-to-end latency) with an error-budget burn-rate alert.
- Rebuild the infrastructure in Terraform/Terragrunt, including the IAM bindings and alert policy.
