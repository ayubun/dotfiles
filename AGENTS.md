# dotfiles

last verified: 2026-12-28

## purpose

this repository owns machine bootstrap, shell setup, harness installation, and updater wiring

## stack

- bash and zsh installers
- platform-specific setup under `programs/mac/` and `programs/ubuntu/`

## execution model

- `install.sh` automatically runs matching scripts under platform `programs/` directories and then `programs/*.sh`
- files under `programs/` are executable installer inventory, not a general script library
- helpers invoked or sourced by installers belong under `dependencies/`
- use a non-`.sh` extension for dependency helpers that must never match installer globs
- on ubuntu, `programs/ubuntu/memwatch.sh` installs a root `memwatch.service` each boot (coder root disks reset on restart). it runs `configs/memwatch/memwatch.bash`, which writes per-boot memory samples, low-memory snapshots, and kernel, systemd, and coder agent journal lines to `~/.local/state/memwatch/` (older boots gzipped, 30 days, 300 MB cap)
- on ubuntu, `programs/ubuntu/voice-e2e-packages.sh` runs `~/ai-brain-discord/skills/testing-voice-call-end-to-end/host-packages.sh` by path each run, so the voice-e2e apt packages return after a root disk reset. it skips when ai-brain-discord is not cloned and fails when the repo exists but the script moved; rename both together
- on ubuntu, `programs/ubuntu/grype.sh` installs a pinned grype to `/usr/bin` for the `nimbus` scanner of `ayubun/izumi`, which runs it on tsuki. it pins the sha-256 of each archive, so change `VERSION` and both hashes together. it uses no shared function, so it also runs directly, outside `install.sh`, and it downloads the public archive with plain `curl` and no github token
- on mac, `programs/mac/grype.sh` installs the homebrew formula `grype` for the same scanner on izumi. it is not in `programs/mac/packages.sh`, so it also runs directly without the other packages
- on mac, `programs/mac/gui-path.sh` installs the `dev.ayu.gui-path` login agent, which runs `configs/gui-path/publish.bash` at login to publish the login shell `PATH` to launchd for gui apps such as t3 code
- `scripts/` holds operator scripts that a human runs by hand; `install.sh` never runs them
- the per-minute cron runs `updaters/all.sh`. it runs `updaters/update-repos.sh`, which fast-forwards the managed repositories, and then `ai-brain ledger sync --if-due`, which pushes this machine's ledger files to the `ledger` branch of ai-brain. the sync uses the network, skips itself when its last attempt is less than one hour old, and is not part of `dependencies/post-update.bash`. `all.sh` skips it when `~/.local/bin/ai-brain` is missing or has no `ledger` command, and writes a failure of it to the cron log about one time each hour. when `all.sh` cannot write its report stamp (`ledger-failure-report.stamp` in `logs/updater-state/`), it calls the sync only in the run of minute 00
- before the ledger step, `all.sh` runs `ai-brain secrets sync --if-login-changed`, which does nothing unless a claude login or logout needs a key sync. a failure goes to the cron log about one time each hour (`claude-login-failure-report.stamp`), or at each try when that stamp is not writable, and does not stop the later steps
- after the ledger step, `all.sh` runs `ai-brain cap import --if-due`, which imports cap discord threads into t3 and starts `/sync` turns for new cap posts. the import skips itself when its last successful run is less than five minutes old, and it exits without a network call on a machine that has no cap configuration file (`~/ai-brain-discord/services/cap-acp/config.toml`). `all.sh` skips it when the binary has no `cap` command, when the ledger step fails, and in each run that skips the ledger step. it writes a failure of it to the cron log about one time each hour, with its own report stamp (`cap-import-failure-report.stamp`). when it cannot write that stamp, it calls the import only in the run of minute 00
- before the ledger step, `all.sh` runs `programs/pi.sh --update`. it reads the approved version from `adapters/pi/pi-version` on the fetched `origin/main` of ai-brain, not from the checkout. when another version is in use, it installs the approved one beside it, runs `pi --version` and `ai-brain check --pi` on the new copy, and moves `~/.local/bin/pi` only when both pass. it waits while `adapters/pi` of the checkout differs from that commit, because the pi extensions are links into the checkout. an interrupted or failed run leaves the old version in use. a plain `programs/pi.sh` run does the same when pi already works, without the wait after a failure. it tries a failed version again after 6 hours. the result is in `~/.local/state/ai-brain/pi-update.json` (`schema`, `status` `ok` or `failed`, `wanted`, `installed`, `reason`, `at`), and the npm and check output is in `pi-update.json.log` beside it. nothing deletes old versions (about 160 MB each), because a running pi process can still load files from them. the `updating-pi` skill in ai-brain approves versions
- after any run in which the set of repository heads differs from the last successful run, the cron runs `dependencies/post-update.bash`. the hook runs `dependencies/ai-brain-cli.bash build` to rebuild `~/.local/bin/ai-brain` when `~/ai-brain/tools/cli` changed, then `dependencies/reconcile-opencode-links.bash` (config, plugins, lib), `dependencies/reconcile-pi-links.bash` (pi settings, models, extensions), `ai-brain generate` (OpenCode 2 only, renders the agents, skills, and instructions of OpenCode, pi, claude code, and codex, and owns their generated links, for claude code in `~/.claude`, where it also sets the default model in `settings.json`, and for codex in `~/.codex`, where it also adds missing keys to `config.toml` and approves the ai-brain hooks), `ai-brain secrets sync`, `dependencies/reconcile-claude-settings.bash`, which adds missing claude code settings from `~/ai-brain/adapters/claude/settings.json`, removes the old `opus[1m]` default, and moves the old status line path to ai-brain, and `dependencies/reconcile-claude-api-key-helper.bash`, which keeps the claude `apiKeyHelper` in `~/.claude/settings.json` only while `ai-brain secrets provider-mode claudeAgent` prints `api-key`, because the helper outranks a claude subscription login
- the hook's `generate` rewrites tracked `opencode.jsonc` tier pins when they disagree with `tiers.json`, so commit `opencode.jsonc` together with any `tiers.json` change (`ai-brain check` catches a stale pin before commit)
- anything the updater must apply after a pull belongs in `dependencies/post-update.bash`; keep it idempotent, sudo-free, and offline. the one exception is the cli rebuild, which tries an offline build first and retries online when the offline build fails. the cron build skips a failed source hash for up to 6 hours or until the source changes, but `ai-brain-cli.bash ensure` always retries
- `ai-brain secrets sync` (the rust cli in `~/ai-brain/tools/cli`) syncs the age-encrypted API keys from ai-brain `secrets/`. `programs/ai-brain.sh` builds the cli through `dependencies/ai-brain-cli.bash ensure`. the helper installs rustup when a non-work machine has no cargo, because the installer runs before `programs/rust.sh`. `~/ai-brain/environment/secrets.md` says what agents may run
- when `~/.local/bin/ai-brain` is missing, `repo_lock_acquire` and `repo_lock_release` fail for every repository; build it with `bash ~/dotfiles/dependencies/ai-brain-cli.bash ensure`
- `programs/claude-artifact.sh` installs a private npm claude code under `~/.claude-artifacts` with its own claude.ai login (one manual `auth login`, printed when missing) and links `dependencies/claude-artifact.bash` to `~/.local/bin/claude-artifact`; the ai-brain `claude-artifact.ts` opencode plugin calls it
- on OpenCode 2, `dependencies/sync-opencode-auth.zsh` stores the keys through `opencode auth import` and `auth switch` (stdin only) and logs out older key credentials, because OpenCode 2 reads its legacy auth file only once and a stored credential wins over the environment. it uses the running service when there is one, else `--standalone`

## opencode major

- `~/ai-brain/adapters/opencode` decides the OpenCode major: `opencode.jsonc` means OpenCode 2, `opencode.json` means OpenCode 1. `programs/opencode.sh` and `dependencies/reconcile-opencode-links.bash` read that shape and never choose on their own
- `dependencies/opencode-install.bash` is the shared helper (pinned installs into any bin dir, running-process check); it is sourced, never run
- on OpenCode 2, `programs/opencode.sh` installs the latest release from `opencode.ai/update/api/latest/cli/npm`, never below `OPENCODE_V2_DEFAULT_VERSION` (the floor, used when the lookup fails), and never downgrades a newer binary such as one from a T3 one-click update. a downgrade breaks sessions, because older releases cannot decode messages that newer releases wrote. raise the floor after an upgrade that changes the session format
- `scripts/opencode-v2-sandbox.sh` installs OpenCode 2 beside OpenCode 1 under `~/opencode-v2-sandbox` with its own XDG roots and an `opencode-v2` wrapper; it changes nothing in the primary install
- every OpenCode 2 install defaults its managed service to port 49374; the sandbox sets 49375 so both can run
- `scripts/opencode-cutover.sh` archives the OpenCode 1 config, data, and state under `~/.local/share/opencode-backups/<stamp>/`, keeps the old binary as `~/.opencode/bin/opencode-<version>`, installs OpenCode 2 to the primary path, and relinks. it refuses while OpenCode 1 processes run and requires the OpenCode 2 adapter on ai-brain main
- `scripts/opencode-cutover-here.sh` is the one-shot for a machine that should run OpenCode 2 before the branches merge: it stops t3, waits for OpenCode 1 processes to exit, checks out `origin/opencode-v2` in the three repositories on a local tracking branch, runs the cutover, waits for the database migration to report `completed`, verifies agents and config, and starts t3 again. run it from a plain shell, never from inside an opencode session. once `origin/main` contains the branch, the updater moves a clean `opencode-v2-<host>` checkout back to `main` and deletes the local branch
- `scripts/opencode-rollback.sh [stamp]` restores that archive, reinstalls the recorded OpenCode 1 binary, moves the OpenCode 2 directories aside, and pins ai-brain and ai-brain-discord to main's last OpenCode 1 commits (`OPENCODE_V1_*_COMMIT` in `dependencies/opencode-install.bash`, not the manifest) on a local `opencode-v1-rollback` branch, which the updater leaves alone (no upstream). sessions created on OpenCode 2 are not carried back. rollback restores the OpenCode 1 agent links from its archive; `ai-brain generate` must not run on the restored OpenCode 1 adapter

## verification

- run `bash -n` or `zsh -n` for every changed shell script
- before you test anything that runs tmux, directly or through a script or an alias, read "Tmux safety" in `~/ai-brain/knowledge/opencode/index.md`; it limits the tmux commands that automated work can run
- run targeted scripts under `programs/tests/` when the affected installer has coverage
- run `updaters/tests/update-repos.test.sh` when the updater changes
- run `bash updaters/tests/all.test.sh` when `updaters/all.sh` changes

## boundaries

- keep credentials out of this repository; provisioning may consume exported environment variables without printing them
- keep installer changes idempotent because startup provisioning can run them again
