# Hy4.1 Flash NVFP4 on four DGX Sparks

Serve [RadixArk/Hy4.1-flash-NVFP4](https://huggingface.co/RadixArk/Hy4.1-flash-NVFP4) with [TensorFold](https://github.com/ashhart/TensorFold) on a four-node switchless ConnectX-7 ring. One copy of the checkpoint lives in Spark 4's Hugging Face cache. Spark 1 runs the OpenAI-compatible API and controls the other three ranks.

| Default | Configuration |
|---|---|
| Engine | Native TensorFold, TP4, one GB10 per rank, text only |
| Model | NVFP4 routed experts, resident Engram tables, BF16 paged KV |
| Serving | 1,048,576 tokens per request, up to 32 streams sharing one KV pool |
| Transport | Direct RoCE v2 relay for small exchanges, NCCL ring for larger transfers |
| Memory | Disk spill disabled, swap limit of zero for each rank service |
| Storage | Temporary read-only NFSv4.0 views over ConnectX |
| Client | `http://<spark-1-address>:8888/v1` with bearer key `dummy` by default |

**Use a trusted network.** Spark 1 listens on `0.0.0.0:8888`. The published `dummy` value gives anyone who can reach the port inference and read access. Restrict access to trusted clients before starting. For a different key, create a mode-0600 file named `api.keys` on Spark 1 containing one line of the form `hy41[inference,read]: YOUR_KEY`. Use letters, digits, dots, underscores or hyphens. Keep the private rank secret separate.

## Prerequisites

- Four 128 GB DGX Sparks with the [NVIDIA manual ring](https://build.nvidia.com/spark/connect-multiple-sparks/advance) already working in order 1 → 2 → 3 → 4 → 1. The reference ring used 200 Gb/s links, MTU 1500 and IPv4 RoCE v2 at GID index 3. This recipe leaves the network configuration alone.
- On all four, use a regular account with noninteractive SSH from Spark 1, Docker Engine access, Linux NFSv4 client support, Python 3.11+, Bash, systemd user services, cgroup v2 swap accounting, CUDA 13, cuBLAS and RDMA drivers. Check that `systemctl --user` works over SSH. Enable user lingering if the services must survive logout.
- On Spark 1, install Git, curl, xz-utils, build-essential and the CUDA 13 toolkit with `/usr/local/cuda/bin/nvcc`. Allow outbound access to GitHub, Zig downloads, Docker Hub and Ubuntu package mirrors for setup. Keep the four GPUs free when preparing and starting.
- Keep TCP 29550 and 29557 available for the cluster, TCP 22049 on the designated storage links and TCP 8888 on the head. Keep NFS and distributed traffic private.

## 1. Check the model on Spark 4

The recipe expects [this revision](https://huggingface.co/RadixArk/Hy4.1-flash-NVFP4/tree/1e84bce5843fd80cb48d9bc0c8cfe9bc1b543be9) in the standard cache at `~/.cache/huggingface/hub`. The manifest covers 36 files, including 28 weight shards, totaling about 211.4 GiB. If already cached, skip the download. Otherwise run this **once on Spark 4** with the Hugging Face CLI after checking the model license.

```bash
hf download RadixArk/Hy4.1-flash-NVFP4 --revision 1e84bce5843fd80cb48d9bc0c8cfe9bc1b543be9
```

Keep the cache intact while serving. The launchers run offline and never fetch model weights.

## 2. Configure and prepare on Spark 1

```bash
mkdir -p ~/llm
cd ~/llm
git clone https://github.com/aakaash9/Hy4.1-Flash-NVFP4-4x-DGX-Spark.git
cd Hy4.1-Flash-NVFP4-4x-DGX-Spark
cp cluster.env.example cluster.env
${EDITOR:-nano} cluster.env
./prepare.sh --check-config
./prepare.sh
```

Edit the SSH aliases, head management IP, management interface, HCA names, GID and eight fabric addresses. The example assumes identical interface names across nodes. Use `ip -br -4 addr` and `ibdev2netdev` on each Spark to match addresses to ports. Keep `cluster.env` private and review it as shell code.

| Reader | Route to the cache | Variables for each link |
|---|---|---|
| Spark 1 | Direct to Spark 4 | `one_to_four` ↔ `four_to_one` |
| Spark 3 | Direct to Spark 4 | `three_to_four` ↔ `four_to_three` |
| Spark 2 | TCP relay on Spark 3, second rail to Spark 4 | `two_to_three` ↔ `three_to_two`, then `three_to_four_b` ↔ `four_to_three_b` |

Preparation verifies every file's SHA-256 on Spark 4, builds the engine and a recipe-local NCCL library on Spark 1, and provisions `~/llm/hy41-tp4-worker` on Sparks 2–4. It generates an owner-only inter-rank secret and checks that all four ranks have matching files. Docker builds the small storage helpers on their respective nodes. TensorFold runs directly on the host. No system NCCL libraries are replaced.

Run preparation again after changing the configuration or updating the checkout, while stopped. To use an existing compatible switchless NCCL build, set `nccl_lib` in `cluster.env` to its location on each Spark.

## 3. Start, check and stop

Run these commands from the checkout on Spark 1.

```bash
./start.sh
./status.sh
```

Wait for **Ready** before sending requests. The start command returns during loading. Check `serve.log` in the checkout and the three worker directories if any rank exits. The API accepts the exact model ID below. Replace the address with Spark 1's LAN or Tailscale address.

```bash
BASE='http://<spark-1-address>:8888/v1'
curl -fsS "$BASE/chat/completions" \
  -H 'Authorization: Bearer dummy' -H 'Content-Type: application/json' \
  -d '{"model":"RadixArk/Hy4.1-flash-NVFP4","messages":[{"role":"user","content":"What is 6 times 7?"}],"reasoning_effort":"none","max_tokens":64}'
```

Run `./stop.sh` before restarting or after a failed load. It stops these four user services, releases the NFS readers, then stops the relay and export. If a node is unreachable, restore connectivity and retry shutdown so active readers retain their server. Host swap settings stay unchanged.

## Capacity and reference measurements

**32 streams share the pool.** In the reference run, TensorFold allocated 8,194 pages of 256 tokens each per rank. Each active request reserves `ceil((prompt_tokens + max_tokens + 16) / 256)` pages. Include template, reasoning and response tokens in the budget. The engine sizes the pool at startup according to free memory. Check `./status.sh` for the actual page count.

| Concurrent requests | Equal token budget per request at 8,194 pages |
|---:|---:|
| 1 or 2 | 1,048,576 |
| 4 | 524,272 |
| 8 | 262,128 |
| 16 | 131,056 |
| 32 | 65,520 |

The table gives calculated limits. You can set lower ceilings at launch, for example `CONTEXT=262144 PARALLEL=8 ./start.sh`.

### End-to-end results

The [tested recipe commit](https://github.com/aakaash9/Hy4.1-Flash-NVFP4-4x-DGX-Spark/commit/abc911df44851c2724ec9a4a1d7004b881ecc662) was built from source on a four-Spark ring with the default settings above. All four ranks used the same newly built engine and local NCCL library. One existing checkpoint on Spark 4 passed the full SHA-256 check. The client ran on a separate Mac over the LAN.

| Test | Observed result |
|---|---|
| Startup | 499.6 s from launch to API discovery, including 494.1 s of engine loading. Initial setup and checkpoint hashing excluded. |
| Single stream | 32.1 output tokens/s during decode in one 256-token streaming response with thinking off. First content reached the client in 98 ms. |
| 32 short requests | All 32 decoded concurrently. Each returned 128 tokens, totaling 4,096 in 12.509 s, about 327 output tokens/s aggregate including prefill. |
| Long-context retrieval | Correctly returned a word embedded near the middle of 1,048,448 uncached input tokens. The request allowed 128 output tokens and finished in 805.4 s. |
| Three full-window reservations | Short prompts with large output limits. Two decoded together, one waited and all finished. |
| Memory and shutdown | All four rank services recorded zero peak swap and zero OOM events. Shutdown released the ranks, relay, NFS containers and volumes. |

These are individual runs. The million-token retrieval and 32-stream batch were separate tests. The swap limits apply to the rank services only.

**API coverage.** Plain chat, reasoning, streaming and a two-turn automatic tool call passed. The default build omits `libtfgrammar.so`. Forced tool calls (`tool_choice: "required"`) and strict JSON schema output returned HTTP 400.

## Reproducibility and checks

The build combines [the server revision](https://github.com/ashhart/TensorFold/commit/f0845cb0fccc2133661d7e343f176f14b081a1e9) from [#11640](https://github.com/ashhart/TensorFold/pull/11640) with the [Hy4.1 loader changes](https://github.com/ashhart/TensorFold/pull/11622) through `9c2b80c2`. It verifies the combined Git tree and uses Zig 0.17.0 with the Spark CUDA target. The optional local build uses [NVIDIA NCCL 2.30.7](https://github.com/NVIDIA/nccl/commit/73cf112295c33aee2b895f329f592f2a9b4b0f97) and gates tree and PAT connection setup on `NCCL_SKIP_TREE_CONNECT` for this ring-only launcher.

- `./test.sh` runs offline syntax, manifest, configuration, mocked lifecycle, API and failure-cleanup checks.
- `./build.sh --source-only` and `./build-nccl.sh --source-only` fetch and prepare the pinned sources without CUDA or model files.
- If NFS setup fails, check the address pairs, Docker logs for `hy41-tp4-export` on Spark 4 and the user journal for `hy41-tp4-relay.service` on Spark 3. The temporary export is restricted to the three configured source addresses and exposes the read-only model repository cache, including its blobs and any other cached revisions of this model.
- If a rank fails the swap check, verify cgroup v2 delegation and `memory.swap.max`. The launcher refuses to serve if it cannot enforce a zero limit.

The recipe scripts are [Apache-2.0 licensed](LICENSE). TensorFold, NCCL and the model retain their own licenses. This repository contains no weights, compiled engines or cluster credentials.
