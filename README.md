# Blockmachine Miner

> [!WARNING]
> **Existing setup-kit users: do not run `git pull` in the checkout used by your running kit.** The current `main` removes files mounted into the gateway container. Existing containers may keep running until the next restart, reboot, or Docker daemon restart, at which point the gateway will fail to start.
>
> To keep the kit, pin that checkout to the last kit release, [`setup-kit-final`](https://github.com/taostat/blockmachine-miner/tree/setup-kit-final) (commit `1f729b6`). See [Existing deployments](#existing-deployments) for exact keep-running and migration commands.

- [How it works](#how-it-works)
- [Node Eligibility Requirements](#node-eligibility-requirements)
- [How you are paid](#how-you-are-paid)
- [How routing works](#how-routing-works)
- [Getting started](#getting-started)
- [What your endpoint must do](#what-your-endpoint-must-do)
- [Pricing](#pricing)
- [Secret rotation](#secret-rotation-zero-downtime)
- [Day-to-day operations](#day-to-day-operations)
- [CLI reference](#cli-reference)
- [Troubleshooting](#troubleshooting)

## How it works

```
Customer → Gateway → Your Node
                ↓
         Logs & Verification
                ↓
         Validators score you
                ↓
         Emissions paid per CU served
```

1. You run your own node for your chosen chain, fronted by an endpoint you operate that provides TLS and authenticates requests from the Blockmachine network
2. The protocol gateway routes customer RPC requests among eligible nodes by their live routing score (see [How routing works](#how-routing-works))
3. Validators read gateway logs, verify correctness, and submit weights on-chain each epoch (~72 minutes)
4. Each chain's share of the miner pool goes to its busiest eligible nodes, split by CU served (see [How you are paid](#how-you-are-paid))

## Node Eligibility Requirements

Eligibility is **per chain and per node**. A node failing on one chain does not affect your
nodes on other chains.

### Universal requirements (every chain, every node type)

| # | Requirement | What we check |
|---|---|---|
| U1 | **Correct chain** | `eth_chainId` (or the substrate genesis hash on TAO) matches the chain you registered the node on. |
| U2 | **Honest node type** | You declare `archive` or `full`. The declaration is verified (see below). Claiming archive without archive state is an eligibility failure, not a scoring nuance. |
| U3 | **Reachable as registered** | The exact endpoint URL you registered must accept WebSocket connections and answer JSON-RPC on it. If your endpoint lives under a path, register the URL **with** the path. We test what you registered, not what you meant. |
| U4 | **At the tip** | The node tracks the chain head. It must stay within **90 seconds of chain progress** of the highest head we can see on that chain — see *Staying at the tip* below for the per-chain block allowance. A node that persistently lags the network tip is not serving the chain. |
| U5 | **Standard responses** | Correct JSON-RPC 2.0 shapes, including on errors. Proxies that return HTML error pages, rewrite error codes, or inject non-standard responses fail this. |
| U6 | **Standard subscriptions** | `eth_subscribe(["newHeads"])` (or substrate equivalent) must work and actually deliver notifications. |
| U7 | **Consistent identity** | For EVM nodes, `web3_clientVersion` must match the chain's accepted-client list (enforced at registration and re-checked continuously). Masking what you run is an eligibility failure. |
| U8 | **Continuous service** | A required feature must be served **continuously**, not occasionally. A feature that works some of the time is treated as not served. (Brief reconnect blips are tolerated; flapping is not.) |
| U9 | **One node, one UID** | Each node may be registered under only one UID. Presenting the same node behind more than one UID is Sybil activity, whatever ports, domains, TLS certificates or coldkeys are used to disguise it. Running different chains under different UIDs is allowed: one UID can serve some chains and another UID the rest. Every coldkey involved in Sybil activity is banned, and its nodes are removed from customer traffic and payout. |

### Archive node requirements

A node declared **archive** must serve **blocks, state, logs, traces (where the chain requires
them) and transaction lookups all the way back to genesis**: any transaction in any block must
be retrievable by its hash, so must its receipt, and so must the events that transaction
emitted.

- Verified by random sampling: we ask for full blocks, state reads and (where the chain's
  clients support it) traces at randomly chosen historical heights across the entire chain
  history. There is no depth that is safe to prune.
- Geth-family clients (geth, bor and their forks) keep only a recent transaction index unless
  told otherwise: `--history.transactions=0` (geth 1.14 and later) or `--txlookuplimit=0`
  (older geth, bor) keeps every transaction retrievable by hash. Geth sets this itself under
  `--gcmode=archive`; check that your client and mode do the same.
- **Logs are pruned with the receipts.** On every EVM chain the log index lives with the
  receipt data, so the setting that decides how much receipt history your client keeps also
  decides how far back `eth_getLogs` will answer: `--prune.receipts` on reth,
  `--prune.distance` on erigon, `--gcmode=archive` on geth-family clients. Keeping block
  bodies is not enough. An archive node must answer `eth_getLogs` for any block in the chain's
  history, not only for recent ones. Applies from the eligibility run after this note is
  published.
- The samples are never announced in advance and never reused, so there is nothing to warm and
  nothing to precompute. The only way to pass is to hold the data.
- An archive node must also serve everything a full node serves.

### Full node requirements

A node declared **full** must serve the chain head and the recent range correctly:

- Full blocks, state, logs and transaction lookups by hash (with their receipts) for at least
  the **last 100 blocks**, except where a chain sets its own floor (below). Changes are
  published here before they apply.
  - **Robinhood Chain: the last 5,000 blocks.** Robinhood makes a block every 100 ms, so 100
    blocks is ten seconds of history; 5,000 blocks (about eight minutes) is the floor a full
    node must serve. Applies from the eligibility run after this note is published.
  - **Polygon: the last 250 blocks.** Polygon makes a block every 2 seconds, so 100 blocks is
    three minutes of history; 250 blocks (about eight minutes) is the floor a full node must
    serve. Applies from the eligibility run after this note is published.
  - **Arc: the last 395 blocks.** A full node must serve blocks, state, logs and transaction
    lookups across this range.
  - **Ethereum: the last 10,000 blocks.** This is not a new demand on your hardware: it is
    what reth `--minimal` and erigon `--prune.distance=10064` already retain by default, less
    a small safety margin, and it is the depth the gateway has always routed to non-archive
    ETH backends. Stating it here makes the published floor match what we actually ask for —
    previously the document said 100 while registration required 10,000, so a node built
    exactly to this page could be refused and not told why. Every ETH full node currently
    registered already meets it. Applies from the eligibility run after this note is
    published.
- **Logs are included in that range.** On every EVM chain `eth_getLogs` must answer for any
  block inside your node's floor above, and the log index is pruned with the receipt data
  (see the archive section for the client settings that govern it). Applies from the
  eligibility run after this note is published.
- **One number per chain, and it is both what we send you and what we ask of you.** Your
  chain's floor above is the whole of it: blocks, state, logs, receipts and transaction
  lookups alike. Requests older than it go to archive nodes, not to full nodes, so a full
  node is never sent historical work it did not promise — and eligibility is judged against
  that same floor and nothing deeper. If your chain's full nodes hold far more than the
  floor says, tell us: the way that work reaches you is a deeper published floor for the
  chain, measured against the nodes actually registered before we publish it, and it moves
  both what you are sent and what you must hold. Applies from the eligibility run after this
  note is published.
- All universal requirements above.
- **Eligibility never asks a full node an archive-depth question**, and a node is never
  penalised for honestly being a full node. Declaring `full` while actually serving archive
  is fine; declaring `archive` while serving full is not.

### Per-chain requirements

| Chain | Accepted client families | Mempool | Trace/debug | State proofs |
|---|---|---|---|---|
| **Ethereum** (`eth`, chain-id 1) | reth, erigon, ethrex | ✅ | ✅ | ❌ |
| **BSC** (`bsc`, 56) | geth, reth | ✅ | ✅ | ✅ |
| **Base** (`base`, 8453) | geth, reth | ❌ | ✅ | ✅ |
| **Optimism** (`optimism`, 10) | geth, reth | ✅ | ✅ | ✅ |
| **Polygon** (`polygon`, 137) | bor only (not erigon/geth) | ✅ | ✅ | ✅ |
| **Arc** (`arc`, chain-id 5042) | reth | ❌ | ✅ | ✅ |
| **Scroll** (`scroll`, 534352) | geth, reth | ✅ | ✅ | ✅ |
| **Mantle** (`mantle`, 5000) | geth, reth | ❌ | ✅ | ✅ |
| **Arbitrum One** (`arbitrum`, 42161) | geth, nitro | ❌ | ✅ | ✅ |
| **Robinhood Chain** (`robinhood`, 4663) | geth, nitro | ❌ | ✅ | ✅ |
| **TAO (Bittensor)** (`tao`) | subtensor | ✅ | ❌ | ✅ |

**Polygon Bor API configuration.** Polygon miners must run Bor; geth and Erigon are not
accepted. Bor's `trace` API is required for Polygon eligibility; nodes that do not expose it
will not be eligible. Both `enabletrace = true` and the `trace` API in the JSON-RPC lists
below are required; nodes missing either are not eligible. Configure both in `bor.toml`:

```toml
[jsonrpc]
enabletrace = true

[jsonrpc.http]
api = ["eth", "net", "web3", "txpool", "bor", "debug", "trace"]

[jsonrpc.ws]
api = ["eth", "net", "web3", "txpool", "bor", "debug", "trace"]
```

Mempool is not required on Base, Mantle, Arbitrum, or Robinhood (private sequencers) or Arc (only
validators hold its pending pool; miner nodes receive no pending transactions).

**Arc RPC methods.** To enable Arc-specific JSON-RPC methods, start the node with:

```
--enable-arc-rpc
```

Arc nodes must also expose the `debug` and `trace` RPC namespaces to satisfy the trace/debug requirement above.

**TAO requires unsafe RPC methods.** Every TAO node, full or archive, must answer `state_queryStorage`. A node that refuses it with error `4003`, `RPC call is unsafe to be called externally`, is not eligible. Add this flag to the `node-subtensor` command line and restart the node:

```
--rpc-methods=unsafe
```

Keep `--rpc-external`; on its own it serves only the safe method set. Unsafe methods include administrative calls, so do not leave the node's RPC port open to the internet: allow only the miner gateway to reach it.

**EVM transaction submission.** Every EVM node, full or archive, must serve `eth_sendRawTransaction`. The registry submits a deliberately invalid, zero-value signed transaction with invalid signature values and a gas limit below the intrinsic minimum; it can never be included on-chain. An observed transaction-validation response demonstrates service; a method-not-found response, unrelated error, timeout, or transport failure does not. The check is currently report-only and will not gate eligibility until the fleet-wide shadow results have been reviewed.

**Why proofs are first-class.** Proof-emitting methods (`eth_getProof` on EVM chains,
`state_getReadProof` on substrate) return answers that can be verified mathematically against
the block's state root — no comparison node, no trust. Where the chain's clients emit proofs,
we verify them, and a proof that does not check out is treated as a wrong answer, not a
formatting quirk.
### Staying at the tip

Your node must stay within **90 seconds of chain height**. We do not ask your node
where the chain head is and measure back from there — a node that has stopped
following the chain would pass that test forever, answering questions about its own
frozen head. We compare your node's head against the **highest head we can see
across all nodes on that chain**.

Ninety seconds is the same allowance everywhere. The block count differs only
because the chains run at different speeds:

| Chain | Full node | Archive node |
|---|---|---|
| **Ethereum** (`eth`) | 9 blocks | 55 blocks |
| **BSC** (`bsc`) | 208 | 1,385 |
| **Base** (`base`) | 458 | 3,050 |
| **Optimism** (`optimism`) | 48 | 320 |
| **Polygon** (`polygon`) | 63 | 415 |
| **Arc** (`arc`) | 188 | 1,250 |
| **Scroll** (`scroll`) | 90 | 595 |
| **Mantle** (`mantle`) | 48 | 315 |
| **Arbitrum One** (`arbitrum`) | 378 | 2,515 |
| **Robinhood Chain** (`robinhood`) | 972 | 6,475 |
| **TAO (Bittensor)** (`tao`) | 8 | 50 |

- **Archive nodes get ten minutes, not ninety seconds.** An archive node that is
  behind is usually behind because it is doing expensive historical work, which is
  the job we are paying it for.
- **The allowances are sized from the fastest we have ever seen each chain run.**
  Several chains routinely beat their own published block time, so sizing from the
  documented figure would quietly make the rule stricter than ninety seconds. This
  way ninety seconds is a floor: when a chain is running slowly, the same block
  count buys you more time, never less.
- **Falling behind is treated as temporary**, and is retried before anything is
  flagged (see *How testing works*). A node catching up after a restart is not a
  node that has failed.
- These numbers change only when a chain changes its block speed, and any change is
  published here before it applies.

### How testing works

- Every node is re-tested **regularly and automatically**. Tests are randomly timed; there is
  no schedule to prepare for.
- A failure that looks transient (a timeout while your node is under heavy load, a brief
  disconnect) is retried before any flag is set. A node is never flagged on a single ambiguous
  observation.
- A failure that cannot be transient (wrong chain ID, a required method returning
  "method not found", pruned state on a declared archive) flags immediately.
- **New nodes are tested first, with priority.** A newly registered node must pass the full
  eligibility battery for its chain and type **before** it becomes eligible for traffic and
  incentive. You will not wait long: new-node tests jump the queue.
- Your node's current eligibility, the reason for any flag, when it was last tested, and when
  it will be re-tested are all visible in the miner API.

### What eligibility failure means

- **No traffic** routed to that node on that chain.
- **No incentive** earned by that node on that chain — a node that is not eligible is not in
  the payout set at all.
- Fix the issue, pass the next test, and both come back automatically.

## How you are paid

Miners receive 41% of subnet 19 alpha emissions each epoch (7,200 blocks, about 24 hours).
Under Bittensor's emission split, validators receive 41% and the subnet owner 18%. Customer
payments are a separate flow.

- The miner pool is divided equally across the chains currently included in scoring.
- On each chain, **90%** goes to the **five eligible UIDs that served the most CU on archive
  requests** in the epoch, shared in proportion to that CU. A UID outside the top five gets no
  part of this portion.
- The other **10%** goes to the **ten UIDs eligible for the full-node tier that served the most
  CU on non-archive requests**, shared in proportion to that CU.
- A UID that is not eligible for a tier, or that served no CU in that tier's requests, receives
  no share of it.
- Validators turn each UID's dollar target into allocation weight using payout CU valued at
  the bid. The bid changes how many payout CU represent that target; it does not change the
  target's dollar value. Weights are shares of the miner pool, so a UID receives its share of
  the 41%, not a guaranteed dollar amount.

Eligibility lets a node take part. It does not guarantee traffic or income.

## How routing works

Among eligible nodes on a chain, the gateway routes requests by each node's **live routing
score**. A higher score makes a node more likely to receive requests, and so to serve more CU.
It does not guarantee traffic or override eligibility.

```
score = S × R^1.5 × L × Lr × P × T
```

- **S, success rate:** falls as errors rise, reaching its 5% floor at 4.75% errors.
- **R, reliability:** a day counts as good when at least 95% of its requests succeed. Only the
  last three days count; R reaches full value after three good days.
- **L, latency:** the rolling-hour p95. Full marks at or below 20 ms for archive nodes and
  1 ms for full nodes, zero at 1,000 ms. In between,
  `L = 1 − ((p95 − minimum) ÷ (1,000 ms − minimum))^0.3`. If the current hour has fewer than
  100 requests, the last hour with enough requests is used.
- **Lr, 15-second latency:** the same curve applied to the p95 of replies from the last 15
  seconds, so a sudden slowdown lowers routing within seconds. Replies are capped at
  1,000 ms, and a request still unanswered after one second counts as 1,000 ms. With fewer
  than 20 replies in the window, Lr stays at 1. Lr changes a node's routing share, and so how
  much CU it serves; it does not change the payout formula or eligibility.
- **P, price:** the peer-group median bid divided by your bid, capped at 3; a zero bid scores
  zero. The accepted bid is currently fixed at $0.50 per million CU, so P does not
  distinguish nodes.
- **T, slow responses:** the rolling-hour p99 compared with the higher of the chain's median
  p99 and 100 ms. At or below that baseline T is 1; twice the baseline gives 0.5, with a 5%
  floor.

Your live score, its factors, your eligibility and payout estimates are public on the
[miner performance page](https://blockmachine.io/miners). The full explanation is on the
[incentive mechanism page](https://blockmachine.io/incentive-mechanism).

## Getting started

**You bring the node.** Provisioning, syncing, disk sizing and snapshots are your
responsibility — we provide the gateway that fronts your node and the CLI that registers and
manages it. Your node must meet the eligibility requirements for its chain and declared type.

### Install the Blockmachine CLI

The CLI requires Python 3.10+ and can run anywhere — your laptop, a management server, or on the miner node itself. It's the control panel for registering nodes, managing secrets, and setting prices across your fleet without SSH-ing into each machine.

```bash
pip install blockmachine
```

### Testnet vs Mainnet

For testnet, all `bm` CLI commands require the `--testnet` flag:

```bash
bm --testnet miner login
bm --testnet miner add --endpoint wss://... --alias my-node --secret '...' --price 0.01
```

For mainnet (the default), use `bm` without the flag.

**Testnet requirement:** You need a Bittensor hotkey registered as a miner on **netuid 417** (the Blockmachine testnet subnet). Register your hotkey before using the testnet CLI:

```bash
btcli subnet register --netuid 417 --subtensor.network test
```

### Authenticate

```bash
bm miner login              # mainnet
bm --testnet miner login    # testnet
```

This uses a device authorization flow: the CLI displays a URL and code, then polls until you approve in a browser. The browser does not need to be on the same machine — you can run `bm miner login` on a headless server and open the URL on your phone or laptop. If a browser is available locally, it opens automatically.

### Register the node

Using the CLI (wherever you installed it), register your node with the bearer secret configured at your endpoint:

```bash
bm miner add \
  --endpoint wss://203.0.113.50 \
  --alias my-node \
  --secret '<secret configured at your endpoint>' \
  --price 0.01

# For testnet, prefix with --testnet:
bm --testnet miner add \
  --endpoint wss://203.0.113.50 \
  --alias my-node \
  --secret '<secret configured at your endpoint>' \
  --price 0.01
```

Or run `bm miner add` with no flags for interactive prompts.

`bm miner add --region us-east` registers the node for the US East region (default `eu`). Each region's registration is separate, with its own node id, secret and eligibility. Pass `--region us-east` to `rm`, `update`, `secret ...` and `show` to act on the US East registration. US East is not serving traffic yet and does not earn yet; this will be announced.

**What happens during registration:**
- The CLI connects to the registry and creates your node entry
- For IP-based endpoints, the CLI fetches and pins your TLS certificate fingerprint (so the gateway can verify your identity via cert pinning)
- For domain endpoints, standard CA verification is used (no pinning needed)
- Your secret is hashed and stored — the gateway uses it to authenticate when routing requests to you
- Your price bid is recorded for the next epoch

### Verify and receive traffic

Once your node is synced and your endpoint is reachable, the network starts routing traffic to you.
Verify everything is working:

```bash
bm miner test <alias>              # Test TLS, optional health, and authenticated RPC
bm miner show                      # Check status and last seen timestamp
```

`bm miner test` checks TLS, makes an optional health request, and performs an authenticated `system_health` RPC call. You can also test before registering with `bm miner test --endpoint <url> --secret '<secret>'`.

Once traffic is flowing, check your node's performance:

```bash
bm miner metrics [alias]           # Quality score, latency, success rate
```

## What your endpoint must do

You choose and operate the node and its public-facing proxy. The proxy implementation is up to you; the registered endpoint must:

- Be a `wss://` URL. You may use any hostname, port, and URL path, and must register the exact URL that serves your node's JSON-RPC and WebSocket API.
- Serve TLS. A domain endpoint needs a certificate trusted by standard certificate authorities. For an IP endpoint, any certificate is accepted when its SHA-256 fingerprint is captured during `bm miner add`; after changing that certificate, update the pin with `bm miner update --repin`.
- Require `Authorization: Bearer <secret>` and reject missing or invalid credentials with HTTP 401. During secret rotation, accept both the active and next secrets until promotion is complete. Current eligibility checks do not independently test unauthenticated access, so enforce this at your endpoint.
- Forward authenticated HTTP JSON-RPC and WebSocket upgrade requests to your node, preserving the registered URL path. Keep WebSocket connections open for long-lived subscriptions; the reference configs use a one-hour read timeout.
- Optionally return HTTP 200 for `GET http://<host>/health` on port 80. This makes the CLI's diagnostic health check pass; it is not required for registry eligibility or traffic routing. The CLI check uses this fixed HTTP URL even when your registered endpoint uses another port or path.

The examples in [`examples/nginx/`](examples/nginx/) show one way to implement this contract. They are reference configuration templates, not a managed service: you provide the TLS certificate, run and update nginx, and choose how to reach your node. `miner-gateway.tao.conf.template` forwards to one WebSocket port; `miner-gateway.eth.conf.template` routes HTTP JSON-RPC and WebSocket upgrades to separate ports.

The templates use `${...}` placeholders. Replace only the named placeholders with your values; preserve nginx variables such as `$http_authorization` and `$request_uri`. For example, render the TAO template with:

```bash
envsubst '${SECRET_V1} ${SECRET_V2_LINE} ${BACKEND_HOST} ${BACKEND_PORT} ${SSL_CERT_PATH} ${SSL_KEY_PATH}' \
  < examples/nginx/miner-gateway.tao.conf.template \
  > /etc/nginx/conf.d/miner-gateway.conf
```

Set `SECRET_V2_LINE` to an nginx map entry such as `"Bearer <next-secret>" 1;` while rotating, or to an empty string otherwise. The ETH template additionally needs `BACKEND_HTTP_PORT`, `BACKEND_WS_PORT`, and `DNS_RESOLVER` (an address reachable by nginx for resolving the backend hostname). Never commit real bearer secrets or private TLS keys.

### Existing deployments

**Do not run `git pull` in the checkout used by the existing setup kit.** The gateway container bind-mounts files from that checkout. Pulling the removal from `main` deletes those sources; the current container can stay up temporarily, but it will fail on its next restart, reboot, or Docker daemon restart.

The final kit release is the [`setup-kit-final` tag](https://github.com/taostat/blockmachine-miner/tree/setup-kit-final), at commit `1f729b6154c464876f92f1cf50adf70690c06e5f`.

#### Keep the existing kit

Use the install directory you chose (the default is `/root/blockmachine-miner`) and pin it to the tag. These commands also restore the kit files if you already pulled the removal:

```bash
cd /root/blockmachine-miner
git fetch origin tag setup-kit-final
git checkout --detach setup-kit-final
docker compose up -d
```

If your setup used the TLS overlay for certificate renewal, start it with:

```bash
docker compose -f docker-compose.yml -f docker-compose.tls.yml up -d
```

Leave this checkout on `setup-kit-final`; do not pull `main` into it.

#### Migrate to a proxy you operate

Keep the old checkout pinned to `setup-kit-final` while you build and test the replacement. Get the current endpoint contract and reference configs in a separate checkout:

```bash
git clone --branch main https://github.com/taostat/blockmachine-miner.git /root/blockmachine-miner-reference
```

Configure your proxy using `/root/blockmachine-miner-reference/README.md` and `/root/blockmachine-miner-reference/examples/nginx/`. Test a new endpoint before switching traffic:

```bash
bm miner test --endpoint wss://<new-host-or-port>/<path> --secret '<configured endpoint bearer>'
```

If the registered URL changes, update and test the node:

```bash
bm miner update <alias> --endpoint wss://<new-host-or-port>/<path>
bm miner test <alias>
```

Only after the replacement endpoint passes the authenticated RPC check, stop the old kit. Run the command matching your setup from the pinned checkout:

```bash
cd /root/blockmachine-miner
docker compose down
```

For a setup using the TLS overlay:

```bash
docker compose -f docker-compose.yml -f docker-compose.tls.yml down
```

The old endpoint URL, bearer secret, and certificate pin can remain unchanged if your replacement serves the same endpoint. There is no automated migration; keep the old kit pinned until the replacement is ready.

## Pricing

You set a price in USD per Compute Unit (CU). A CU represents the normalized computational cost of serving a specific RPC method. Different methods cost different amounts of CU (a simple balance query costs less than a transaction trace).

Price is one factor in the routing score (see [How routing works](#how-routing-works)). The accepted bid is currently fixed at $0.50 per million CU, so price does not currently distinguish nodes. Only successful responses (HTTP 200 with a JSON-RPC `result`) count as CU served.

Set or update your price:

```bash
bm miner price set --price 0.01    # USD per CU, effective next epoch
bm miner price show                # Current price
bm miner price history             # Price history
```

## Secret rotation (zero downtime)

Rotate your bearer token without dropping any traffic:

1. **Set the new secret as `next` in the registry:**
   ```bash
   bm miner secret set --secret '<new-secret>'
   ```

2. **Configure your endpoint to accept both secrets.** Apply the new configuration using the reload procedure for your proxy. It must accept both the active and next secrets before you promote the new one.

3. **Promote the new secret to `active`:**
   ```bash
   bm miner secret promote
   ```
   The gateway now sends requests using the new secret.

4. **Remove the old secret from your endpoint configuration** and reload your proxy.

## Day-to-day operations

### Monitoring

```bash
bm miner show                      # Node status, endpoint, last seen
bm miner ls                        # List all your nodes
bm miner metrics [alias]           # Quality score, latency, success rate
```

`bm miner metrics` reports network scoring data; it does not read host or node metrics from your server. Use the monitoring and service-management tools for the node and proxy you operate.

## CLI reference

All commands below default to mainnet. Add `--testnet` after `bm` for testnet: `bm --testnet miner ...`

```bash
# Authentication
bm miner login                         # Authenticate with miner scopes
bm miner status                        # Check auth status
bm miner logout                        # Clear stored tokens

# Node management
bm miner add                           # Register a node (interactive)
bm miner use <alias>                   # Set active node for commands
bm miner ls                            # List all nodes
bm miner show [alias]                  # Show node details
bm miner update [alias] --endpoint ... # Change endpoint or alias
bm miner update [alias] --repin        # Recapture an IP endpoint's certificate fingerprint
bm miner rm [alias]                    # Remove a node

# Secrets
bm miner secret set [alias]            # Set bearer token secret
bm miner secret show [alias]           # Show secret metadata
bm miner secret promote [alias]        # Promote next secret to active

# Testing & scoring
bm miner test <alias>                  # Test TLS, optional health, and auth RPC
bm miner test --endpoint <url> --secret '<secret>'  # Test before registering
bm miner metrics [alias]              # Quality score, latency, success rate

# Pricing
bm miner price set [alias] --price ... # Set price per compute unit
bm miner price show [alias]            # Show current price
bm miner price history [alias]         # Show price history

```

When `[alias]` is omitted, the active node (set via `bm miner use`) is used.

## Troubleshooting

**Authentication errors:** Run `bm miner login` to re-authenticate, then `bm miner secret show` to verify your secret is registered.

**Node not receiving traffic:** Check `bm miner show` — status should be `active`. If `pending`, the gateway hasn't connected yet (the node may still be syncing). If `unreachable`, verify that the exact registered URL is reachable from the network and that your proxy forwards JSON-RPC and WebSocket traffic.

**TLS errors for an IP endpoint:** The registered fingerprint may no longer match the certificate. After changing the certificate, run `bm miner update --repin` to capture its new fingerprint.

**TLS errors for a domain endpoint:** Confirm the certificate is currently valid and trusted by standard certificate authorities, and that the registered hostname resolves to your endpoint.
