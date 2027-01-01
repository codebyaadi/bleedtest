# Bleedtest: design document

> **Pull the plug on your app thousands of times. See if it bleeds data.**

| | |
|---|---|
| Status | Draft 3, 2027-01-01. Nothing is built yet. |
| Scope | **Phase 1:** power-cut testing (sections 1–18). **Phase 2:** agent mode (section 19). |
| Working title | Previously "PlugPull" |
| Language | [Blood](https://github.com/anomalyco/blood) (pre-alpha; v0.0.29 is the latest release at the time of writing) |
| Development | Windows. No Ubuntu or WSL2 needed. |
| VM tests | GitHub Actions, on Linux x86-64 with KVM |
| Version 1 runs on | Linux x86-64 with KVM. Running VMs directly on Windows is a possible later addition (section 13). |

**About the name.** A bleeding test measures how well blood clots after a small cut. Bleedtest makes small cuts in an app's power supply and checks whether the data loss stops. A GitHub search on 2027-01-01 found no repository with this name. Package registries, domains and trademarks have not been checked.

---

## 1. Summary

Bleedtest runs an app in a small virtual machine and records everything it writes to a virtual disk. It then works out what the disk could contain if the power had failed at different moments. It restarts the app from each of those disks and reports any that lost data or stopped the app from starting.

```text
$ bleedtest run recipes/valkey out

Recorded      1 run, XFS
Tested        412 power cuts, 57 different outcomes
Result        FAIL: 1 bug

[1] App started, but lost its identity
    File      nodes.conf is empty (it had 2 valid versions during the run)
    Cut at    disk event #1874
    Cause     the rename reached the disk, but the file's contents did not
    Replay    bleedtest replay out/bug-1
```

*This output shows the goal. The numbers are invented.*

**Phase 2** adds *agent mode*: an AI coding agent works in a VM on a copy of your project, and the same recorded disk shows what it changed, undoes mistakes and tests the app it built. Sections 1–18 describe phase 1 unless they say otherwise.

## 2. The problem

A successful `write()` does not mean data is on the disk. The operating system and the drive both hold data in memory first. An app must ask for data to be made permanent, usually with `fsync`, and in the right order. If it doesn't, a power cut can leave files empty, full of zeros or out of date.

Ordinary tests don't catch this, because killing a process does not lose the operating system's cached data. Only a power cut or a kernel crash does.

**Evidence that it matters:**

- [Valkey issue 5984](https://github.com/valkey-io/valkey/issues/5984) (open when checked): some saves of `nodes.conf` skip `fsync`. On XFS the file can come back empty, and the node silently takes a new identity. On default ext4 it can come back as zeros, and the server refuses to start.
- [cloud-init issue 7078](https://github.com/canonical/cloud-init/issues/7078) (open when checked): a missing `fsync` can leave empty files that break startup.
- [Pillai et al., OSDI 2014](https://www.usenix.org/conference/osdi14/technical-sessions/presentation/pillai): 60 crash vulnerabilities in 11 widely used systems.

## 3. Goals and non-goals

### Goals for version 1

1. Test an **unmodified** Linux app, with no source code needed.
2. Use a **real filesystem** (ext4 and XFS) instead of a model of one.
3. Report only states allowed by the disk rules in section 6. **Avoiding false alarms matters more than finding every bug.**
4. Make every reported failure replayable from saved files.
5. Give useful results **without a custom checker**, and better results with a small one.
6. Return output an AI coding agent can act on: JSON, clear exit codes and a cause.

### Non-goals for version 1

- Running AI agents, which is phase 2 (section 19)
- Windows or macOS apps, and NTFS or APFS
- Clusters of several machines
- Proving an app is safe. A clean result means "no bug found in the states we tested".
- Broken hardware: bit rot, or drives that ignore flush requests
- Finding bugs in the filesystem itself. Any that appear are reported separately.

## 4. Existing tools

| Tool | What it does | How Bleedtest differs |
|---|---|---|
| [unsynced](https://github.com/zaydmulani09/unsynced) | Records system calls, models the possible disk states and runs your checker on each. **The closest competitor.** | Uses a real filesystem, captures `mmap` writes once they reach the disk, and restarts the app itself |
| ALICE (OSDI 2014) | The original research tool for this idea | `unsynced` describes it as unmaintained |
| LazyFS | Injects lost writes through FUSE | Bleedtest searches for failing states |
| [dm-log-writes](https://docs.kernel.org/admin-guide/device-mapper/log-writes.html) | A Linux kernel feature that logs block writes for replay | Aimed at filesystem developers. Bleedtest adds search, app checks, shrinking and reports |

**What we can honestly claim:** the underlying technique is known. The new part is packaging block-level recording, automatic app restarts, failure shrinking and agent-friendly reports into one command.

**Where `unsynced` is better:** it needs no VM, so it should be much lighter to run. It can also explore orderings that POSIX allows but today's ext4 and XFS don't produce. Bleedtest finds failures that a *specific real filesystem* can produce. The two are complementary, and the README should say so.

## 5. How it works

```text
             HOST (Linux)                                  GUEST VM
 ┌────────────────────────────────────────┐      ┌─────────────────────────┐
 │ bleedtest                              │      │ guest agent             │
 │                                        │serial│  starts app and workload│
 │  controller ◄──────────────────────────┼──────┤  reports "saved" events │
 │      │                                 │      │                         │
 │      ▼                                 │      │ app ─► ext4 or XFS      │
 │  disk server ◄── NBD ── QEMU ◄─────────┼──────┤          on test disk   │
 │      │                                 │      └─────────────────────────┘
 │      ▼                                 │
 │  event log ─► state builder ─► checker VMs ─► shrinker ─► report         │
 └────────────────────────────────────────┘
```

### The five stages

1. **Record.** Boot the VM, start the app and run a workload. The disk server logs every write and flush.
2. **Generate.** Build the disk states that a power cut could leave behind.
3. **Check.** Mount each state in a VM, start the app and inspect it.
4. **Shrink.** Reduce each failure to the fewest lost writes that still cause it.
5. **Report.** Produce terminal output, JSON and one HTML file.

### Why a network disk (NBD)?

NBD is a small, documented protocol that QEMU can use directly as a disk. The disk server can therefore be an ordinary Blood program with no kernel driver. The [NBD specification](https://github.com/NetworkBlockDevice/nbd/blob/master/doc/proto.md) also defines exactly what a flush guarantees, which section 6 depends on.

### Two disks per VM

- **System disk:** holds the OS and the app, and is read-only. Temporary changes go to memory.
- **Test disk:** holds only the app's data. This is the only disk that is recorded and cut.

**Consequence:** the recipe must place *all* of the app's lasting data on the test disk. Anything saved elsewhere vanishes on restart and would look like a bug. The control tests in section 8 are designed to catch this mistake.

## 6. The power-cut model

This is the most important part. If it is wrong, every result is worthless.

### Recorded events

| Event | Meaning |
|---|---|
| `WriteStart(id, offset, data, fua)` | The guest asked for a write |
| `WriteDone(id)` | We told the guest it finished. It may still be in the drive's cache. |
| `FlushStart(id)` / `FlushDone(id)` | The guest asked for earlier writes to become permanent |
| `Ack(text)` | The app or workload said something was saved |

One thread assigns all event numbers, so the log has a single order.

The recording is a folder with two files. `events.txt` has one event per line, in the plain-text format described at the top of `bleed_core/recording.blood`. `blocks.bin` holds every version of every written block, and a block's content number is its position in that file.

**Requests that arrive together:** the server takes everything that has arrived before it answers any of it, and records all the starts before any finish. A client that sends a write and a flush without waiting for a reply gets no promise about that write.

**Known limit:** a flush can still arrive in the moment between that check and our reply. The log then says the write was protected, although the client hadn't seen it finish. An app that waits for its writes isn't affected, but it means we could miss a possible state. We never invent an impossible one.

### Rules

For a power cut immediately after event `c`:

1. **Must survive:** every write whose `WriteDone` came before the `FlushStart` of a flush that finished by `c`.
2. **Must survive:** every write marked `fua` whose `WriteDone` came by `c`.
3. **May or may not survive:** every other write that started by `c`.
4. **Cannot exist:** any write that started after `c`.

A **legal disk state** is the starting disk, plus all writes from rules 1 and 2, plus any subset of the writes from rule 3. They are applied in log order.

### Details that are easy to get wrong

- **Writes still in progress when a flush starts are not protected by it.** Only finished writes are.
- **Overlapping writes in progress:** the guest should not issue these. If it does, mark the affected blocks as uncertain for the rest of the log, and never report a bug that depends on them.
- **Ids are never reused.** NBD lets a client reuse a request number once it is finished, so the disk server must give each request its own id in the log.
- **Torn writes:** a large write may survive partly. Version 1 presents a disk with 4096-byte logical blocks and treats each block as all-or-nothing. Large writes are split into blocks that can be lost separately.
- **Ack timing:** an `Ack` travels over a different channel from disk traffic, so it may arrive late. That is safe: a late `Ack` can only make us expect *less*. We must never record one early.
- **Discard and write-zeroes:** not advertised in version 1, so the guest shouldn't send them. `bleed_nbd` answers any refused request with an error and reports it, and the disk server then stops the recording.
- **Block size:** a client that doesn't ask for the block size during the handshake is turned away, because it might send writes smaller than a block.

### Required QEMU behavior

The VM must pass flushes through and must not hide them. Milestone 1 must verify all of these:

- The guest sees a write-back cache on the test disk
- An `fsync` in the guest produces a flush in our log
- QEMU's own host-side caching is off for the test disk (`cache=none` or equivalent)
- The guest reports 4096-byte logical blocks

## 7. Choosing which states to test

With 30 unprotected writes there are over a billion combinations. We test the most realistic first:

| Tier | States | Why |
|---|---|---|
| 1 | At each flush: lose *everything* unprotected | Simple and highly realistic |
| 2 | At each write: keep everything so far | Like a drive with no cache |
| 3 | Lose exactly one block, or keep exactly one | Finds ordering bugs |
| 4 | Random subsets from a fixed seed | Finds complex combinations |

The report always names the tier, so developers can judge how likely a failure is.

### Removing duplicates

- **Before the VM:** identify each state by a hash of its changed blocks, updated as blocks change. Skip repeats.
- **After mounting:** hash the recovered files, including names, contents, sizes and permissions. Many different disks recover to the same files, so the app is tested once per unique combination of **files and expected acknowledgements**.

The second step matters most for speed, because starting the app is likely to be the slowest part.

### Making rare bugs show up

One recording only contains the timing that happened in that run. Two options widen the risky windows:

- **`latency`:** delays write completion, like a slow disk.
- **`commit_pressure`:** a helper regularly calls `fsync` on an *unrelated* file on the test disk, which makes the filesystem commit its journal.

Both are legal behavior on a real system. The Valkey report used the same ideas: a delayed disk, and an `fsync` elsewhere on the filesystem.

## 8. Deciding whether data was lost

### Checks

| Check | Needs setup? | Result |
|---|---|---|
| Filesystem mounts | No | Separate "filesystem problem" report |
| App becomes ready before the timeout | A readiness command | **Fail** |
| App stays up for a few seconds | No | **Fail** |
| A file is empty or all zeros, but never was in the healthy run | No | **Warning only** |
| Acknowledged data is still there | A `verify` command | **Fail** |

An odd-looking file is only a warning because the app may recover from it. A failure needs evidence that the *app* is broken or that *acknowledged* data is missing.

### Built-in recipes

Bleedtest ships ready-made recipes, so common apps need no checker. Version 1 covers **SQLite, Valkey and PostgreSQL**. For any other app, the user supplies a start command and a readiness command, and can add `verify` for stronger checks.

**An app's documented settings define what counts as a bug.** If a database documents that a mode may lose the last second of data, losing it is not a bug. Recipes must encode this.

### Control tests

Before testing any power cuts:

1. Shut down cleanly and restart. All checks must pass.
2. Test the final state with nothing lost. All checks must pass.
3. Repeat the first control. The result must be the same.

If a control fails, the **recipe** is broken. Bleedtest stops and says so.

### Confirming a failure

Failures that end the same way and leave the same files empty are grouped. The first example of each group is run three more times from a fresh copy. It is reported as a bug only if it fails every time. Otherwise it is listed as "unstable".

## 9. Recipe format

A recipe is a folder with a `recipe.toml` and any files the app and its tests need. In the VM the folder is `/recipe`, and the app must keep all its data in `/data`.

```toml
name = "settings-safe"
filesystem = "xfs"          # or "ext4"
disk_mb = 512               # can be left out, like memory_mb
memory_mb = 256

[app]
start = "sh app.sh"         # must keep running, not move to the background
ready = "test -e /tmp/ready"
ready_timeout_s = 10

[test]
workload = "sh workload.sh" # runs `ack TEXT` each time the app says something is saved
verify = "sh verify.sh"     # receives those TEXT lines on stdin; can be left out

[record]
commit_pressure = true
```

Unknown settings are refused, so a typing mistake can't go unnoticed. Still to come: `latency_ms`, a seed and a limit for the search, and system images for apps that need more than the recipe's own files.

**How `ack` works:** it writes its text straight to a reserved block after the filesystem. The text therefore lands in the recording in exact order with the app's own writes, with no second channel to keep in step. It doesn't flush anything, and the app's filesystem never sees it. The same blocks tell a checker VM which state it has and what was promised.

`verify` exits with `0` for good, `1` for data loss, and anything else for "the checker itself broke". That last case is never reported as an app bug.

## 10. Checking states quickly

Booting a VM for every state would be too slow. Instead:

1. Boot one or two checker VMs and keep them running.
2. For each state, the disk server presents a temporary copy-on-write view of the disk.
3. The guest mounts it, runs the checks, stops the app and unmounts.
4. The server discards the changes and switches to the next state.

**Main danger: the guest reusing cached data from the previous state.** This would silently give wrong results. Protections:

- Unmount and drop the block cache between states
- Store the state's ID in a reserved block outside the filesystem, and read it with direct I/O before mounting
- Recheck every failure in a **freshly booted VM** before reporting it
- Recheck a random sample of *passing* states the same way, to catch missed failures

If the kernel crashes or hangs, that VM is replaced and the state retried once.

## 11. Shrinking and explaining

### Shrinking

Start with the set of lost blocks. Repeatedly put some back and keep any smaller set that still fails *in the same way*. The result is small, but not guaranteed to be the smallest.

### Explaining

1. Map disk blocks to files by asking the guest filesystem which blocks each file uses.
2. Label the remaining blocks as filesystem metadata.
3. Describe the pattern, for example "metadata survived, but the contents of `nodes.conf` did not".

Bleedtest suggests a fix only when the pattern is clear. Otherwise it shows the facts. A later version can trace system calls in a second run to point at the exact missing `fsync`.

## 12. Output

```text
out/
  report.html        timeline, one page, works offline
  report.json        for scripts and AI agents
  bug-1/
    recipe.toml
    recording.log    all disk events
    loss.json        the cut point and lost blocks
    versions.json    kernel, QEMU, app and Bleedtest versions
```

| Exit code | Meaning |
|---|---|
| 0 | No bug found |
| 1 | Bug found |
| 2 | Bad recipe or failed control test |
| 3 | Bleedtest or VM error |

**Privacy:** a recording contains everything the app wrote. Recipes should use made-up data, and the tool must warn users before they share a bug folder.

**For AI agents:** the command line and JSON come first. An MCP server is a small wrapper to add later.

## 13. Blood implementation

### Packages

| Package | Job | Host access |
|---|---|---|
| `bleed_core` | Event log, power-cut rules, state choice, hashing, shrinking | None (`caps: []`) |
| `bleed_nbd` | NBD messages, as pure encode/decode | None (`caps: []`) |
| `bleed_recipe` | Recipes, files for the VM, and what the VM answers | None (`caps: []`) |
| `bleed_report` (later) | JSON and HTML | None (`caps: []`) |
| `bleed_host` | The `bleedtest` command: sockets, files, QEMU processes | Files, network, processes |

The program inside the VM is a shell script for now (`system/init`).

The important logic has **no access to the outside world**. The compiler enforces this through package capabilities, so it can be tested quickly and repeatably.

### Working with a pre-alpha language

- **Pin one compiler version** for the whole project. Upgrade only between milestones, with all tests passing.
- **Keep concurrency simple.** Use a polling loop and separate processes. Avoid `race` and `with_timeout` in critical paths, since there are [open reports of hangs](https://github.com/anomalyco/blood/issues/9136).
- **Bounds:** limit message sizes, log size and queue lengths. Never trust a length sent by the guest.
- **Don't use `std.Unsafe`.** Nothing in this design should need it.
- **Exit plan:** the recording format is documented and language-neutral, so any part can be replaced by a Rust version if Blood blocks progress.

### Where the work happens

| Work | Where |
|---|---|
| Writing code | Windows PC |
| Testing the pure packages: `bleed_core`, `bleed_nbd`, `bleed_report` | Windows PC and GitHub Actions |
| Anything that starts a VM | GitHub Actions |
| Building the program that runs inside the VM | GitHub Actions |

Keep as much logic as possible in the pure packages. Those tests give fast feedback on the development PC, while each VM test needs a push and a wait.

**What GitHub provides.** The repository is public, so its [standard runners](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) are free and unlimited. The Linux x64 machines have 4 CPU cores, 16 GB of memory and 14 GB of storage. Never use larger runners, which are always billed.

**Main caveat.** GitHub says VMs inside its runners are [technically possible but not officially supported](https://docs.github.com/en/actions/concepts/runners/github-hosted-runners), with no guarantees about stability or performance. GitHub has published [steps for enabling KVM access](https://github.blog/changelog/2024-04-02-github-actions-hardware-accelerated-android-virtualization-now-available/) on Linux runners. M0 checks that they work for us.

**Rules for the VM jobs:**

- Check for `/dev/kvm` first, and stop with a clear message if it is missing. Never fall back to slow emulation silently.
- Record the runner image, kernel and QEMU versions with every result.
- Pin the runner image (for example `ubuntu-24.04`), not `ubuntu-latest`.
- Keep each job short, and split long searches across jobs by seed.
- Upload the report and the smallest failing case only. The free plan includes 500 MB of artifact storage.
- Don't rely on timing for a pass or fail, because runner speed varies.
- Store no secrets in jobs that run untrusted code.

**Privacy: a public repository has public logs.** Don't look for *new* bugs in other projects here, because the results would be visible before the maintainers are told. Use a private repository, which has limited included usage, or a private machine. See section 16.

**Backup: QEMU on Windows.** QEMU has a Windows version that can use Windows' own hypervisor. It could connect to the disk server over a local network port, with no WSL2. This is untested, and it needs enough free memory on the PC. Try it if GitHub's runners don't work, or when agent mode needs a local VM.

### Memory budget (phase 1)

These limits keep VM jobs well within a GitHub runner, and leave open the option of running on an ordinary PC later:

| Item | Limit |
|---|---|
| Recording VM | 256–512 MB |
| Checker VMs | 4 at once, 256 MB each by default |
| Disk server | 256 MB, with write data kept on disk |
| Recording size | 1 GB, then stop with a clear message |

## 14. Testing Bleedtest itself

A testing tool has to earn trust.

**Practice apps with known answers:**

| App | Expected result |
|---|---|
| Replaces a file by rename, without `fsync` | Fail on XFS |
| Same, with file and folder `fsync` | Pass |
| Says "saved" before `fsync` | Fail |
| Creates a file, but never syncs its folder | Record what each filesystem does; don't assume |
| Log with no checksum on its last record | Fail with torn writes |
| Same log, with checksums | Pass |

**Tests of the core logic:**

- **Compare with a simple version:** on tiny logs, a slow, obvious implementation lists every legal state. The fast one must never produce a state outside that list.
- **Plant mistakes:** for example, treat unfinished writes as protected by a flush. The tests must catch each one.
- **Same input, same output:** the same recording and seed must choose the same states in the same order.
- **Broken NBD messages:** random and cut-off input must never crash the server.
- **Cross-check:** compare results with `dm-log-writes` on one workload.

## 15. Milestones

Each one ends with a pass-or-stop test. Do them in order.

### M0: Can the tools run?
- **Windows:** install Blood and its build tools, following its [Windows guide](https://github.com/anomalyco/blood/blob/dev/docs/windows-bootstrap.md). Build and test a hello-world program.
- **GitHub:** create a public repository. Add a job that enables KVM and boots a small Linux VM in QEMU.
- **GitHub:** build and test the same Blood program on Linux.

**Pass:** the Blood tests pass in both places, and the VM boots with KVM in 10 separate job runs.
**If Blood fails on Windows:** edit on Windows and run all Blood builds on GitHub.
**If KVM fails on GitHub:** try QEMU on Windows, then a rented Linux server that supports KVM.

### M1: A disk written in Blood
- NBD server, event log, and the QEMU settings from section 6.

**Pass:** the VM formats, mounts and uses the disk; files match after a clean remount; every guest `fsync` test shows a flush in the log.

### M2: Reproduce the Valkey bug ⭐
- Tier 1 only, on XFS. A simple script may start a new VM for each state.

**Pass:** `nodes.conf` comes back empty and the node ID changes. With the missing `fsync` added, the failure disappears.

This is a good first target because the issue includes exact steps, and its author found the file empty at 2,413 of 2,414 flush points on XFS. Use the affected version named in the issue.

**If it fails:** stop and find out why before building anything else.

**Result (1 January 2027): passed.** Valkey 9.2.2 on XFS, Linux 6.8, default settings, with the power cut after each flush and every unprotected block lost:

| Version | Power cuts | `nodes.conf` empty and node ID changed |
|---|---|---|
| As released | 20 | 19 |
| With the missing `fsync` added | 60 | 0 |

The one good state came before the first unsynced save reached the disk. The fixed version has more power cuts because its extra `fsync` calls cause more flushes. The issue's own steps, run without Bleedtest, gave the same answer for both versions. The test is in `tests/valkey/`, and runs on GitHub whenever the disk server changes.

### M3: A real tool
- Recipes, control tests, all four tiers, duplicate removal, reusable checker VMs, JSON output.

**Pass:** every practice app gives its expected result, and SQLite passes in a mode documented as durable.

**Done so far (1 January 2027):** `bleedtest run` with recipes, the control tests, tier 1 and repeated failures. Each state still gets its own VM. Results on GitHub:

| Practice app | Power cuts | Failed | Result |
|---|---|---|---|
| `settings-safe` (XFS) | 94 | 0 | Pass, as expected |
| `settings-unsafe` (XFS) | 62 | 58 | Bug found, as expected |
| `notes-early` (ext4) | 62 | 58 | Bug found, as expected |
| A recipe that keeps data in the wrong place | – | – | Recipe blamed, as expected |

**Still to do:** tiers 2 to 4, removing duplicates by recovered files, reusable checker VMs, JSON output, the other practice apps, and SQLite.

### M4: Explain the failure
- Shrinking, block-to-file mapping, HTML timeline, replay.

**Pass:** someone who has never seen the project can understand the Valkey report without help.

### M5: Show it off
- Test 20 popular apps, starting with small self-hosted ones that save settings files.
- Publish the tool, the method and the results.

**Success:** at least one new bug confirmed by its maintainers. This can't be guaranteed.

## 16. Reporting bugs in other projects

1. Reproduce it in a fresh VM, on the latest version.
2. Read the project's documentation. The behavior may be intentional.
3. Search for existing reports.
4. Write the report by hand: exact steps, filesystem, tier and impact. Don't send bulk or auto-generated reports.
5. Use the project's private security channel if the loss could be a security problem.
6. Search for new bugs in a private repository or on a private machine, because public GitHub Actions logs can be read by anyone.
7. Publish names only after maintainers have had a fair chance to respond.

## 17. Risks

| Risk | Impact | Response |
|---|---|---|
| Wrong power-cut rules | False bugs, lost credibility | Section 14 tests, and fresh-VM confirmation |
| Stale guest cache | Silent wrong results | State ID check, plus rechecking a sample of passes |
| KVM is unreliable on GitHub runners, where it isn't officially supported | VM tests fail or stop working | Checked 10 times in M0; QEMU on Windows or a rented server as backup |
| Slow feedback, since each VM test needs a push | Slower debugging | Most logic in pure packages, tested on the development PC |
| Blood's Windows support is experimental | Problems on the development PC | Build on GitHub instead |
| Blood changes or breaks | Delays | Pinned version, small feature set, Rust exit plan |
| Too slow per state | Few states tested | File-level duplicate removal, realistic tiers first |
| `unsynced` adds the same features | Less unique | Focus on real filesystems, recipes and proven results |
| Few new bugs found | Weaker launch | The tool and the Valkey demo still stand on their own |

## 18. Open questions

1. Can one VM switch disk contents reliably, or must the disk be unplugged and replugged? *Decide in M3.*
2. What is the easiest way to build system images: exporting a Docker image, or a small script? *A small script was enough for M2 (`tests/valkey/vm.sh`). Decide for recipes in M3.*
3. How many states per minute can a GitHub runner check? *Measure in M3, before promising any speed.*
4. Should Btrfs be next? It is copy-on-write, so its failures may look very different.
5. Which license? MIT would match Blood.

## 19. Phase 2: agent mode

> **Let AI build it. See everything it changed. Undo mistakes. Prove the result won't lose data.**

**Where it runs:** agent mode is used live, so GitHub Actions isn't enough for daily use. M6 to M8 can be built and tested there with scripted agents. **M9 and real use need a local VM**: either QEMU on Windows (untested, see section 13) or a Linux machine. Decide this before starting M6.

**Start only after M3 passes.** Agent mode reuses the disk server, the checker VMs and the copy-on-write disk views. It must not delay the power-cut test, which is what makes Bleedtest different.

### 19.1 What it does

An AI coding agent works inside a VM on a *copy* of your project. Your real files don't change until you accept the result.

```text
bleedtest agent -- claude    # start an agent in a VM with a copy of this folder
bleedtest changes            # show what changed
bleedtest undo               # go back to an earlier restore point
bleedtest test               # power-cut test the app it built (needs a recipe)
bleedtest accept             # copy approved changes to the real project
```

### 19.2 Existing tools

Agent sandboxes are common. [nono](https://github.com/nolabs-ai/nono) restricts agents and can roll files back, [Cube Sandbox](https://www.tencentcloud.com/dynamic/blogs/sample-article/101259) restores memory and files together, and [bloodbox](https://github.com/tonychang04/bloodbox) runs agent sandboxes using Rust and Blood.

**Our difference is the link between the two halves:** the same recorded disk shows what the agent changed, undoes it, and tests whether the app it built survives a power cut. Without that link, there is little reason to choose this over the tools above.

### 19.3 What we protect against

| Threat | Protected? |
|---|---|
| Agent deletes or breaks your files | **Yes.** It only has a copy. |
| Agent reads other folders, saved logins or your screen | **Yes**, unless you pass them in |
| Agent contacts an unapproved website | **Yes**, through the network rules below |
| Agent sends project code to an *approved* website | **No** |
| Agent writes harmful code that you accept and run | **No.** Accept warns about risky files, but you must review. |
| Agent escapes through a QEMU or KVM bug | **No.** Keep both updated. |
| Emails, payments or remote database changes | **No.** These can't be undone. |

It also doesn't cover agents that run on your normal desktop, such as Skydive.

### 19.4 Which records can be trusted

The agent may control everything inside its VM, including our guest program. So every record is labeled:

| Record | Source | Trust |
|---|---|---|
| Files changed | Disk, compared in a separate clean VM | Strong |
| Websites contacted, and data volume | Host network proxy | Strong |
| Commands and processes run | Guest program | **Reported by the guest; may be false** |

**Rule: never mount an agent's disk on the host.** A damaged or malicious filesystem could attack the host kernel. Only a helper VM may mount it.

### 19.5 Restore points and undo

The full event log from phase 1 would grow too quickly here, since installing packages alone can write gigabytes. Agent mode uses **copy-on-write layers** instead: one layer per restore point, holding only the blocks that changed.

**Creating a restore point:**

1. Briefly freeze the guest filesystem, which also writes its cached data to disk.
2. Wait for the final flush, then start a new layer.
3. Unfreeze.

Use a timeout. If the guest doesn't respond, mark the restore point as "not clean" and tell the user. A compromised guest can also claim to have frozen when it hasn't, so a restore point is only confirmed once a helper VM has mounted it.

Restore points are made at the start, at a regular interval, on request, and before `test` and `accept`. Making one before every agent action needs support from each agent, so it comes later.

**Two kinds of undo:**

- **Whole disk:** stop the VM and restart it from the restore point. Running programs are lost, and the agent's conversation is *not* rewound. The user must tell the agent what happened.
- **Selected files:** open the old layer read-only in a helper VM and copy the files back.

Undo never deletes newer layers immediately, so an undo can itself be undone. Old layers are merged when the disk limit is reached, after a warning.

### 19.6 Access control

Access is denied unless allowed:

```toml
[agent]
command   = "claude"
memory_mb = 3072
disk_mb   = 8192

[agent.files]
include = ["."]
exclude = [".env", "*.pem", "node_modules"]

[agent.network]
allow = ["api.anthropic.com", "registry.npmjs.org"]
```

- **Files:** copied in at the start. There is no live shared folder, because that would bypass undo. Common secret files are excluded by default and listed on screen.
- **Network:** the VM has no direct internet route. A host proxy allows listed domains and records the domain, time and number of bytes. It doesn't decrypt traffic, so it can't show the contents.
- **Private addresses:** the proxy checks the *resolved* address and blocks the host, the local network and cloud metadata addresses.
- **API keys:** in the first version, the agent's key must be inside the VM, so the agent could leak it. Use a separate key with a spending limit. Keeping the key on the host is a later improvement.
- **Screen:** terminal only at first. The agent cannot see the host's screen.

### 19.7 Accepting changes

This is the only path back to your real files, so it needs the most care:

1. A helper VM lists every added, changed and deleted file.
2. The user reviews the list. Nothing is accepted by default.
3. Reject unsafe paths: absolute paths, `..`, links pointing outside the project, device files, and names that clash on Windows.
4. **Highlight files that can run code later**, such as Git hooks, editor tasks, CI workflows and package install scripts. Changes inside `.git` are always refused.
5. If a real file changed after the copy was made, stop and show the conflict.
6. In a Git project, write to a new branch in a separate worktree. Otherwise, back up the originals first.
7. Write files safely: temporary file, `fsync`, rename, then `fsync` the folder. **Bleedtest must pass its own test.**

### 19.8 Power-cut testing the result

`bleedtest test` takes a restore point, builds a system image from it and runs the phase 1 test in a *different* VM. The project needs a recipe. The agent may draft one, but **the user must approve it**, because a weak checker would make a broken app look safe. The control tests in section 8 still apply.

The JSON result can then go back to the agent, so it can fix the bug and try again.

### 19.9 Memory

| Item | Limit |
|---|---|
| Agent VM | 3 GB by default |
| Helper or checker VM | 1 at a time |
| Agent VM during `test` | Shut down after its restore point is saved |

An ordinary PC may not have this much memory free, so other programs may need to be closed first. `bleedtest agent` checks free memory and refuses to start if there isn't enough.

### 19.10 Extra packages

| Package | Job | Host access |
|---|---|---|
| `bleed_layers` | Restore-point layers and merging | None (`caps: []`) |
| `bleed_policy` | File, network and accept rules | None (`caps: []`) |
| `bleed_proxy` | Network proxy | Network, clock |

Keeping the rules in pure packages means the security decisions can be tested without a VM.

### 19.11 Milestones

**M6: Changes and undo**
- Layers, restore points, change list, both kinds of undo. A script plays the agent.

**Pass:** the script deletes the whole project and fills the disk with junk. Undo restores every file exactly, checked by hash. This works 100 times in a row.

**M7: Access control**
- File copying, network proxy, limits.

**Pass:** a hostile script fails to read an excluded file, reach a blocked site, reach the host or local network, or go around the proxy with direct IP addresses or DNS.

**M8: Accept**
- Review list, conflict checks, safe writing.

**Pass:** all unsafe-path tests are refused, a conflict is never overwritten, and the accept step passes a power-cut test.

**M9: The full demo** ⭐
- A real agent builds a small notes app. Bleedtest finds that a power cut loses a note, the agent fixes it, the test passes, and the user accepts it.

**Pass:** the demo works from a clean install by following the README. The bug may be planted, but the demo must say so.

### 19.12 Risks

| Risk | Response |
|---|---|
| Agent mode swallows the project | It starts only after M3 |
| Too little free memory on the PC | Hard limits, one helper VM, a check at startup |
| No local VM on the development PC | Test QEMU on Windows before M6; otherwise use a Linux machine |
| Users trust it too much | Show section 19.3 in the README and at first run |
| A mistake in `accept` damages real files | Git worktree or backup first; tested in M8 |
| Crowded market | Lead with the power-cut test, not the sandbox |

### 19.13 Open questions

1. How large do layers get in a normal coding session? *Measure in M6.*
2. Can agents that sign in with a subscription work well in a VM, or only with API keys? *Check before M9.*
3. How much slower are installs and builds on the recorded disk? *Measure in M6.*

---

## 20. First tasks

Agent mode does not change these. Phase 1 comes first.

1. [ ] Install Blood on Windows, pin its version and create the workspace
2. [x] Create the public GitHub repository, and confirm that a VM boots with KVM there
3. [x] Write `bleed_core`: the event types and the four rules in section 6, with the slow comparison version
4. [x] Write `bleed_nbd`: handshake, read, write, flush and disconnect
5. [x] Boot a VM with the Blood disk attached (on GitHub, like all VM steps)
6. [x] Reproduce the Valkey bug by following the issue's own steps *without* Bleedtest, to have a trusted reference
7. [x] Reproduce it with Bleedtest
